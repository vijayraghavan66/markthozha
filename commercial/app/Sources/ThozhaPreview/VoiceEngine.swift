import AVFoundation
import AudioToolbox
import CoreAudio
import ThozhaCore

/// Microphone capture (16 kHz mono PCM16) and playback (24 kHz PCM16) for
/// Gemini Live, using AVAudioEngine with Apple's voice-processing I/O, which
/// provides echo cancellation so Thozha's own speech doesn't leak back.
final class VoiceEngine: @unchecked Sendable {
    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let sendFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    var onMic: (@Sendable (Data) -> Void)?
    /// Real RMS levels (0–1) for the island glow and meters.
    private(set) var micLevel: Float = 0
    private(set) var playLevel: Float = 0
    private(set) var running = false
    private(set) var capturing = false
    private var pending = 0
    private let l = NSLock()
    /// 0…1. Higher = quieter speech is passed through. Below the gate the
    /// stream carries silence (same length) so the provider's turn detection still works.
    var sensitivity: Double = 0.5
    var inputDevice: AudioDeviceID?
    var outputDevice: AudioDeviceID?

    var gateLevel: Float { Float(0.0015 + (1 - sensitivity) * 0.018) }

    private func setDevice(_ unit: AudioUnit?, _ id: AudioDeviceID?) {
        guard let unit, var dev = id else { return }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                             &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    private func buildPlayback() {
        engine = AVAudioEngine(); player = AVAudioPlayerNode()
        setDevice(engine.outputNode.audioUnit, outputDevice)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
    }

    /// Full duplex: mic + playback.
    func start() throws {
        if running { stop() }
        buildPlayback()
        let input = engine.inputNode
        setDevice(input.audioUnit, inputDevice)
        try? input.setVoiceProcessingEnabled(true)          // AEC + noise suppression
        let inFmt = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inFmt, to: sendFormat)
        input.installTap(onBus: 0, bufferSize: 1600, format: inFmt) { [weak self] buf, _ in self?.capture(buf) }
        engine.prepare()
        try engine.start()
        player.play()
        running = true; capturing = true
    }

    /// Playback only (voice previews) — the microphone is not opened.
    func startPlayback() throws {
        if running { return }
        buildPlayback()
        engine.prepare(); try engine.start(); player.play(); running = true; capturing = false
    }

    /// Mic level only (setup meter) — nothing is sent anywhere.
    func startMeter() throws {
        onMic = nil
        try start()
    }

    func stop() {
        guard running else { return }
        if capturing { engine.inputNode.removeTap(onBus: 0) }
        player.stop(); engine.stop(); running = false; capturing = false; micLevel = 0; playLevel = 0
        l.lock(); pending = 0; l.unlock()
    }

    private func capture(_ buf: AVAudioPCMBuffer) {
        if let ch = buf.floatChannelData?[0] {
            var s: Float = 0; for i in 0..<Int(buf.frameLength) { s += ch[i] * ch[i] }
            micLevel = sqrt(s / Float(max(1, buf.frameLength)))
        }
        guard let send = onMic, let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * 16_000 / buf.format.sampleRate) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: cap) else { return }
        var fed = false
        conv.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        guard out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        if micLevel < gateLevel { send(Data(count: n * 2)); return }   // gated → silence of equal length
        send(Data(bytes: p, count: n * 2))
    }

    /// Queue model audio (24 kHz PCM16 little-endian).
    func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard running, n > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        let dst = buf.floatChannelData![0]
        var s: Float = 0
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<n { let v = Float(Int16(littleEndian: src[i])) / 32768; dst[i] = v; s += v * v }
        }
        playLevel = sqrt(s / Float(n))
        l.lock(); pending += 1; l.unlock()
        player.scheduleBuffer(buf) { [weak self] in
            guard let self else { return }
            self.l.lock(); self.pending = max(0, self.pending - 1); let idle = self.pending == 0; self.l.unlock()
            if idle { self.playLevel = 0 }
        }
    }

    var isSpeaking: Bool { l.lock(); defer { l.unlock() }; return pending > 0 }

    /// Barge-in: drop queued speech immediately.
    func interrupt() {
        player.stop(); l.lock(); pending = 0; l.unlock(); playLevel = 0
        if running { player.play() }
    }
}

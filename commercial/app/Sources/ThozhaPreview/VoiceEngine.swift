import AVFoundation
import ThozhaCore

/// Microphone capture (16 kHz mono PCM16) and playback (24 kHz PCM16) for
/// Gemini Live, using AVAudioEngine with Apple's voice-processing I/O, which
/// provides hardware echo cancellation so Thozha's own speech doesn't leak back.
final class VoiceEngine: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let sendFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    var onMic: (@Sendable (Data) -> Void)?
    /// Real RMS levels (0–1) for the island glow and the Settings meter.
    private(set) var micLevel: Float = 0
    private(set) var playLevel: Float = 0
    private(set) var running = false
    private var pending = 0
    private let l = NSLock()

    func start() throws {
        guard !running else { return }
        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)          // AEC + noise suppression
        let inFmt = input.outputFormat(forBus: 0)
        converter = AVAudioConverter(from: inFmt, to: sendFormat)
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        input.installTap(onBus: 0, bufferSize: 1600, format: inFmt) { [weak self] buf, _ in self?.capture(buf) }
        engine.prepare()
        try engine.start()
        player.play()
        running = true
    }

    func stop() {
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        player.stop(); engine.stop(); running = false; micLevel = 0; playLevel = 0
    }

    private func capture(_ buf: AVAudioPCMBuffer) {
        if let ch = buf.floatChannelData?[0] {
            var s: Float = 0; for i in 0..<Int(buf.frameLength) { s += ch[i] * ch[i] }
            micLevel = sqrt(s / Float(max(1, buf.frameLength)))
        }
        guard let conv = converter else { return }
        let cap = AVAudioFrameCount(Double(buf.frameLength) * 16_000 / buf.format.sampleRate) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: cap) else { return }
        var fed = false
        conv.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buf
        }
        guard out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
        onMic?(Data(bytes: p, count: Int(out.frameLength) * 2))
    }

    /// Queue model audio (24 kHz PCM16 little-endian).
    func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard n > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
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
            self.l.lock(); self.pending -= 1; let idle = self.pending == 0; self.l.unlock()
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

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
    private var micSink: (@Sendable (Data) -> Void)?
    var onMic: (@Sendable (Data) -> Void)? {
        get { l.withLock { micSink } }
        set { l.withLock { micSink = newValue } }
    }
    /// Called on the main queue when a running capture engine needs rebuilding.
    var onConfigurationChange: (@Sendable () -> Void)?
    /// Real RMS levels (0–1) for the island glow and meters.
    private var micRMS: Float = 0
    private var playbackRMS: Float = 0
    var micLevel: Float { l.withLock { micRMS } }
    var playLevel: Float { l.withLock { playbackRMS } }
    private(set) var running = false
    private(set) var capturing = false
    private var pending = 0
    private let l = NSLock()
    /// 0…1. Higher = quieter speech is passed through. Below the gate the
    /// stream carries silence (same length) so the provider's turn detection still works.
    private var micSensitivity: Double = 0.5
    var sensitivity: Double {
        get { l.withLock { micSensitivity } }
        set { l.withLock { micSensitivity = newValue } }
    }
    /// Nil means the system default. A configured UID must resolve to a current
    /// device; silently falling back can make the app listen on the wrong mic.
    var inputDeviceUID: String?
    var outputDeviceUID: String?

    private func selectedDevice(_ uid: String?, input: Bool) throws -> AudioDeviceID? {
        guard let uid else { return nil }
        guard let id = AudioDevices.id(forUID: uid, input: input) else {
            let kind = input ? "input" : "output"
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_ParamError),
                          userInfo: [NSLocalizedDescriptionKey: "The selected audio \(kind) device is unavailable. Choose another device or use the system default."])
        }
        return id
    }

    private var filter = AmbientSpeechFilter()
    private var playbackGeneration = 0
    private var configurationObserver: NSObjectProtocol?
    private var recoveryGate = AudioRecoveryGate()
    var gateLevel: Float { l.withLock { filter.threshold } }

    private func setDevice(_ unit: AudioUnit?, _ id: AudioDeviceID?) throws {
        guard var dev = id else { return }
        guard let unit else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudio_ParamError),
                          userInfo: [NSLocalizedDescriptionKey: "The selected audio device is unavailable."])
        }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "Could not select the requested audio device (\(status))."])
        }
    }

    private func buildPlayback() throws {
        let requestedOutput = try selectedDevice(outputDeviceUID, input: false)
        engine = AVAudioEngine(); player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        // Connecting/preparing the graph materializes the output AudioUnit on
        // some macOS audio configurations; choose the device only afterward.
        engine.prepare()
        try setDevice(engine.outputNode.audioUnit, requestedOutput)
    }

    /// Full duplex: mic + playback.
    func start() throws {
        if running { stop() }
        try buildPlayback()
        let input = engine.inputNode
        let requestedInput = try selectedDevice(inputDeviceUID, input: true)
        try setDevice(input.audioUnit, requestedInput)
        // Never silently run a speaker/microphone session without the echo
        // cancellation and noise suppression expected by the conversation UI.
        try input.setVoiceProcessingEnabled(true)
        let inFmt = input.outputFormat(forBus: 0)
        converter = nil
        guard inFmt.sampleRate > 0, inFmt.channelCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        l.withLock { stats = Stats(); filter = AmbientSpeechFilter() }
        input.installTap(onBus: 0, bufferSize: 1600, format: inFmt) { [weak self] buf, _ in self?.capture(buf) }
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); engine.stop(); throw error }
        player.play()
        running = true; capturing = true
        watchConfiguration()
    }

    /// Playback only (voice previews) — the microphone is not opened.
    func startPlayback() throws {
        if running { return }
        try buildPlayback()
        engine.prepare(); try engine.start(); player.play(); running = true; capturing = false
    }

    /// Mic level only (setup meter) — nothing is sent anywhere.
    func startMeter() throws {
        onMic = nil
        try start()
    }

    func stop() {
        stopWatchingConfiguration()
        guard running else { return }
        if capturing { engine.inputNode.removeTap(onBus: 0) }
        l.withLock { pending = 0; playbackGeneration += 1; micRMS = 0; playbackRMS = 0 }
        player.stop(); engine.stop(); running = false; capturing = false
    }

    private func watchConfiguration() {
        stopWatchingConfiguration()
        let token = l.withLock { recoveryGate.arm() }
        let observed = engine
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: observed, queue: .main
        ) { [weak self] _ in
            guard let self, self.l.withLock({ self.recoveryGate.consume(token) }) else { return }
            self.onConfigurationChange?()
        }
    }

    private func stopWatchingConfiguration() {
        l.withLock { recoveryGate.disarm() }
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
    }

    /// Capture/conversion counters only; the WebSocket reports writes separately.
    struct Stats: Sendable { var buffers = 0, sentChunks = 0, gatedChunks = 0, sentBytes = 0; var inChannels = 0, inRate = 0.0; var lastSentRMS: Float = 0; var playedBuffers = 0 }
    private(set) var stats = Stats()

    private func capture(_ buf: AVAudioPCMBuffer) {
        guard let chans = buf.floatChannelData else { return }
        let frames = Int(buf.frameLength), nch = Int(buf.format.channelCount)
        // Voice-processing I/O delivers N identical processed channels (9 on the
        // MacBook). AVAudioConverter's default N→1 channel map is [-1], i.e. pure
        // silence — so downmix explicitly to mono from channel 0.
        guard let mono = AVAudioPCMBuffer(pcmFormat: monoFormat(buf.format.sampleRate), frameCapacity: AVAudioFrameCount(frames)) else { return }
        mono.frameLength = AVAudioFrameCount(frames)
        let dst = mono.floatChannelData![0], src = chans[0]
        var s: Float = 0
        for i in 0..<frames { let v = src[i]; dst[i] = v; s += v * v }
        let rms = sqrt(s / Float(max(1, frames)))
        l.withLock { micRMS = rms; stats.buffers += 1; stats.inChannels = nch; stats.inRate = buf.format.sampleRate }
        guard let send = onMic, let conv = converter(for: mono.format) else { return }
        let cap = AVAudioFrameCount(Double(frames) * 16_000 / buf.format.sampleRate) + 16
        guard let out = AVAudioPCMBuffer(pcmFormat: sendFormat, frameCapacity: cap) else { return }
        var fed = false
        conv.convert(to: out, error: nil) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return mono
        }
        guard out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
        let n = Int(out.frameLength)
        let gain = l.withLock { filter.gain(rms: rms, seconds: Double(n) / 16_000, sensitivity: micSensitivity, playing: pending > 0) }
        var r: Float = 0
        for i in 0..<n {
            if gain < 1 { p[i] = Int16(Float(p[i]) * gain) }
            let v = Float(p[i]) / 32768; r += v * v
        }
        l.withLock {
            stats.lastSentRMS = sqrt(r / Float(n)); stats.sentBytes += n * 2
            if gain < 1 { stats.gatedChunks += 1 } else { stats.sentChunks += 1 }
        }
        send(Data(bytes: p, count: n * 2))
    }

    func snapshot() -> Stats { l.lock(); defer { l.unlock() }; return stats }

    private func monoFormat(_ rate: Double) -> AVAudioFormat {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    }
    private func converter(for fmt: AVAudioFormat) -> AVAudioConverter? {
        if let c = converter, c.inputFormat.sampleRate == fmt.sampleRate, c.inputFormat.channelCount == 1 { return c }
        converter = AVAudioConverter(from: fmt, to: sendFormat); return converter
    }

    /// Queue model audio (24 kHz PCM16 little-endian).
    func play(_ pcm: Data) {
        let n = pcm.count / 2
        guard running, n > 0, let buf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
        buf.frameLength = AVAudioFrameCount(n)
        let dst = buf.floatChannelData![0]
        var s: Float = 0
        pcm.withUnsafeBytes { raw in
            // Data is not guaranteed to be Int16-aligned. Decode individual
            // bytes so sliced or externally supplied buffers are safe too.
            let src = raw.bindMemory(to: UInt8.self)
            for i in 0..<n {
                let bits = UInt16(src[i * 2]) | (UInt16(src[i * 2 + 1]) << 8)
                let v = Float(Int16(bitPattern: bits)) / 32768
                dst[i] = v; s += v * v
            }
        }
        let generation = l.withLock { playbackRMS = sqrt(s / Float(n)); pending += 1; return playbackGeneration }
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.l.withLock {
                guard self.playbackGeneration == generation else { return }
                self.stats.playedBuffers += 1; self.pending = max(0, self.pending - 1)
                if self.pending == 0 { self.playbackRMS = 0 }
            }
        }
    }

    var isSpeaking: Bool { l.lock(); defer { l.unlock() }; return pending > 0 }

    /// Barge-in: drop queued speech immediately.
    func interrupt() {
        l.withLock { playbackGeneration += 1; pending = 0; playbackRMS = 0 }
        player.stop()
        if running { player.play() }
    }
}

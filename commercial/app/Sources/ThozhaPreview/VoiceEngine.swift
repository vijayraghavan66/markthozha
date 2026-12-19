import AVFoundation
import AudioToolbox
import CoreAudio
import ThozhaCore

/// Microphone capture (16 kHz mono PCM16) and playback (24 kHz PCM16) for
/// Gemini Live, using AVAudioEngine with Apple's voice-processing I/O, which
/// provides echo cancellation so Thozha's own speech doesn't leak back.
final class VoiceEngine: @unchecked Sendable {
    private struct StageFailure: LocalizedError {
        let stage: String
        let code: Int32
        let message: String
        var errorDescription: String? {
            if code == Int32(kAudioUnitErr_Initialized) {
                return "\(stage) failed: the audio unit was already initialized (OSStatus \(code))."
            }
            if code == Int32(kAudioUnitErr_Unauthorized) {
                return "\(stage) needs microphone permission. Allow Thozha in System Settings > Privacy & Security > Microphone."
            }
            return code == 0 ? "\(stage) failed: \(message)" : "\(stage) failed (OSStatus \(code)): \(message)"
        }

        init(stage: String, error: Error) {
            let ns = error as NSError
            self.stage = stage
            // AVFAudio errors use `com.apple.coreaudio.avfaudio`, not the
            // generic NSOSStatusErrorDomain, but retain the AudioUnit status.
            code = Int32(truncatingIfNeeded: ns.code)
            message = ns.localizedDescription
        }
    }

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

    @MainActor
    private func buildGraph() {
        engine = AVAudioEngine(); player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
    }

    @MainActor
    private func buildPlayback() throws {
        let requestedOutput: AudioDeviceID?
        do { requestedOutput = try selectedDevice(outputDeviceUID, input: false) }
        catch { throw StageFailure(stage: "Speaker device selection", error: error) }
        buildGraph()
        // Connecting/preparing the graph materializes the output AudioUnit on
        // some macOS audio configurations; choose the device only afterward.
        engine.prepare()
        do { try setDevice(engine.outputNode.audioUnit, requestedOutput) }
        catch { throw StageFailure(stage: "Speaker device setup", error: error) }
    }

    /// Full duplex: mic + playback.
    @MainActor
    func start() throws {
        try start(watchConfiguration: true)
    }

    @MainActor
    private func start(watchConfiguration: Bool) throws {
        if running { stop() }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw StageFailure(stage: "Microphone permission", error: NSError(
                domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_Unauthorized),
                userInfo: [NSLocalizedDescriptionKey: "Microphone permission has not been granted."]
            ))
        }
        let requestedInput: AudioDeviceID?
        let requestedOutput: AudioDeviceID?
        do { requestedInput = try selectedDevice(inputDeviceUID, input: true) }
        catch { throw StageFailure(stage: "Microphone device selection", error: error) }
        do { requestedOutput = try selectedDevice(outputDeviceUID, input: false) }
        catch { throw StageFailure(stage: "Speaker device selection", error: error) }
        buildGraph()
        let input = engine.inputNode
        var tapInstalled = false
        var format: AVAudioFormat?
        resetConverter()
        l.withLock { stats = Stats(); filter = AmbientSpeechFilter() }
        do {
            try AudioStartupPipeline.run(
                enableVoiceProcessing: {
                    // Must happen before prepare() can initialize the I/O AudioUnit.
                    do { try input.setVoiceProcessingEnabled(true) }
                    catch { throw StageFailure(stage: "Voice processing", error: error) }
                },
                selectInputDevice: {
                    do { try self.setDevice(input.audioUnit, requestedInput) }
                    catch { throw StageFailure(stage: "Microphone device setup", error: error) }
                    let candidate = input.outputFormat(forBus: 0)
                    guard candidate.sampleRate > 0, candidate.channelCount > 0 else {
                        throw StageFailure(stage: "Microphone format", error: CocoaError(.fileReadCorruptFile))
                    }
                    format = candidate
                },
                prepareEngine: { self.engine.prepare() },
                selectOutputDevice: {
                    do { try self.setDevice(self.engine.outputNode.audioUnit, requestedOutput) }
                    catch { throw StageFailure(stage: "Speaker device setup", error: error) }
                },
                installInputTap: {
                    guard let format else {
                        throw StageFailure(stage: "Microphone tap", error: CocoaError(.fileReadCorruptFile))
                    }
                    input.installTap(onBus: 0, bufferSize: 960, format: format) { [weak self] buf, _ in self?.capture(buf) }
                    tapInstalled = true
                },
                prepareCaptureGraph: { self.engine.prepare() },
                startEngine: {
                    do { try self.engine.start() }
                    catch { throw StageFailure(stage: "Audio engine start", error: error) }
                },
                cleanup: {
                    if tapInstalled { input.removeTap(onBus: 0) }
                    self.player.stop(); self.engine.stop()
                    self.l.withLock { self.pending = 0; self.micRMS = 0; self.playbackRMS = 0 }
                    self.running = false; self.capturing = false
                }
            )
        } catch {
            resetConverter()
            throw error
        }
        player.play()
        running = true; capturing = true
        if watchConfiguration { self.watchConfiguration() }
    }

    /// Playback only (voice previews) — the microphone is not opened.
    @MainActor
    func startPlayback() throws {
        if running { return }
        do {
            try buildPlayback()
            engine.prepare()
            try engine.start()
            player.play(); running = true; capturing = false
        } catch {
            player.stop(); engine.stop(); running = false; capturing = false
            throw error is StageFailure ? error : StageFailure(stage: "Playback engine start", error: error)
        }
    }

    /// Mic level only (setup meter) — nothing is sent anywhere.
    @MainActor
    func startMeter() throws {
        onMic = nil
        try start()
    }

    /// Offline full-duplex readiness probe. It uses the real input path but
    /// detaches the provider callback, stores no audio, and never connects Gemini.
    @MainActor
    func preflightFullDuplex(timeout: TimeInterval = 1.5) async -> AudioPreflightResult {
        guard !running else {
            return .failed(stage: "Full-duplex preflight", code: Int32(kAudioUnitErr_Initialized), message: "An audio session is already active.")
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return .permissionRequired }
        let savedSink = onMic
        onMic = nil
        l.withLock { stats = Stats(); micRMS = 0; playbackRMS = 0 }
        defer {
            if running { stop() }
            onMic = savedSink
            l.withLock { stats = Stats(); micRMS = 0; playbackRMS = 0 }
        }
        do { try start(watchConfiguration: false) }
        catch { return preflightFailure(error, defaultStage: "Full-duplex startup") }

        let deadline = Date().addingTimeInterval(max(0.25, min(timeout.isFinite ? timeout : 1.5, 4)))
        while snapshot().buffers == 0, running, !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        if Task.isCancelled {
            return preflightFailure(CancellationError(), defaultStage: "Full-duplex preflight")
        }
        guard snapshot().buffers > 0 else {
            return .failed(stage: "Microphone input", code: 0, message: "The audio engine started but no input buffer arrived.")
        }
        return .ready
    }

    /// Local speaker check; playback-only graph, synthetic quiet tone, no mic
    /// capture and no network/provider activity.
    @MainActor
    func playLocalTestTone(duration: TimeInterval = 0.22, frequency: Double = 440) async -> AudioPreflightResult {
        guard !running else {
            return .failed(stage: "Speaker test", code: 0, message: "Stop the current audio session before testing the speaker.")
        }
        l.withLock { stats = Stats(); playbackRMS = 0 }
        do {
            try startPlayback()
            play(Self.testTonePCM(duration: duration, frequency: frequency))
            let deadline = Date().addingTimeInterval(max(0.4, min(duration.isFinite ? duration + 0.8 : 1, 3)))
            while isSpeaking, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            let played = snapshot().playedBuffers > 0
            stop()
            return played ? .ready : .failed(stage: "Speaker playback", code: 0, message: "The test tone did not complete on the selected output.")
        } catch {
            if running { stop() }
            return preflightFailure(error, defaultStage: "Speaker setup")
        }
    }

    private func preflightFailure(_ error: Error, defaultStage: String) -> AudioPreflightResult {
        if let failure = error as? StageFailure {
            return AudioPreflightResult.fromFailure(stage: failure.stage, code: failure.code, message: failure.message)
        }
        return AudioPreflightResult.fromError(stage: defaultStage, error: error)
    }

    private static func testTonePCM(duration: TimeInterval, frequency: Double) -> Data {
        let rate = 24_000.0
        let seconds = max(0.08, min(duration.isFinite ? duration : 0.22, 1.0))
        let hz = max(120, min(frequency.isFinite ? frequency : 440, 1_600))
        let count = Int(rate * seconds)
        let fade = max(1, Int(rate * 0.008))
        var data = Data(capacity: count * 2)
        for index in 0..<count {
            let edge = min(1.0, min(Double(index) / Double(fade), Double(count - 1 - index) / Double(fade)))
            let sample = Int16(sin(2 * .pi * hz * Double(index) / rate) * 0.045 * max(0, edge) * 32767)
            var littleEndian = sample.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        return data
    }

    @MainActor
    func stop() {
        stopWatchingConfiguration()
        guard running else { return }
        if capturing { engine.inputNode.removeTap(onBus: 0) }
        l.withLock { pending = 0; playbackGeneration += 1; micRMS = 0; playbackRMS = 0; speechEnd.reset(); bargeIn = BargeInDetector() }
        player.stop(); player.volume = 1; engine.stop(); running = false; capturing = false
        resetConverter()
    }

    @MainActor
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

    @MainActor
    private func stopWatchingConfiguration() {
        l.withLock { recoveryGate.disarm() }
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
    }

    /// Capture/conversion counters only; the WebSocket reports writes separately.
    struct Stats: Sendable { var buffers = 0, sentChunks = 0, gatedChunks = 0, sentBytes = 0; var inChannels = 0, inRate = 0.0; var lastSentRMS: Float = 0; var playedBuffers = 0; var localBargeIns = 0 }
    private var bargeIn = BargeInDetector()
    private var speechEnd = SpeechEndDetector()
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
        let (gain, barge) = l.withLock { () -> (Float, BargeInDetector.Decision) in
            let secs = Double(n) / 16_000
            let g = filter.gain(rms: rms, seconds: secs, sensitivity: micSensitivity, playing: pending > 0)
            let d = bargeIn.feed(micRMS: rms, playRMS: playbackRMS, gate: filter.threshold, seconds: secs, playing: pending > 0)
            if d == .duck { stats.localBargeIns += 1 }
            // Telemetry only: a local speech-end stamp. Never gates audio or ends a turn.
            if speechEnd.feed(rms: rms, gate: filter.threshold, seconds: secs, assistantSpeaking: pending > 0) == .speechEnd {
                LatencyTrace.shared.mark(.speechEnd)
            }
            return (g, d)
        }
        if barge != .none {
            // Duck instantly on local speech; the server's `interrupted` event flushes the queue.
            let vol: Float = barge == .duck ? 0.12 : 1
            DispatchQueue.main.async { [weak self] in self?.player.volume = vol }
        }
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
        // Called on the realtime tap thread; `converter` is also reset from the
        // main thread on start/stop, so every access goes through the lock.
        l.withLock {
            if let c = converter, c.inputFormat.sampleRate == fmt.sampleRate, c.inputFormat.channelCount == 1 { return c }
            let made = AVAudioConverter(from: fmt, to: sendFormat)
            converter = made
            return made
        }
    }
    private func resetConverter() { l.withLock { converter = nil } }

    /// Queue model audio (24 kHz PCM16 little-endian).
    @MainActor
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
    @MainActor
    func interrupt() {
        l.withLock { playbackGeneration += 1; pending = 0; playbackRMS = 0; bargeIn.confirmed() }
        player.stop()
        player.volume = 1
        if running { player.play() }
    }
}

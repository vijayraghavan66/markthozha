import AVFoundation
import Speech
import ThozhaCore

/// Offline voice for Offline mode: on-device speech recognition (`SFSpeechRecognizer` with
/// `requiresOnDeviceRecognition`) and on-device synthesis (`AVSpeechSynthesizer`). Never
/// opened while Gemini Live owns the microphone; refuses to start if on-device recognition is
/// unavailable rather than falling back to Apple's server recognizer.
@MainActor
final class OfflineVoice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = OfflineVoice()
    @Published private(set) var listening = false
    @Published private(set) var speaking = false
    @Published private(set) var status = "Off"
    @Published private(set) var partial = ""
    private let engine = AVAudioEngine()
    private let synth = AVSpeechSynthesizer()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onUtterance: ((String) -> Void)?
    private var silenceTimer: Timer?

    override init() { super.init(); synth.delegate = self }

    /// Whether on-device recognition is available for the user's locale.
    static func onDeviceAvailable(locale: Locale = .current) -> Bool {
        guard let r = SFSpeechRecognizer(locale: locale) else { return false }
        return r.isAvailable && r.supportsOnDeviceRecognition
    }

    func start(onUtterance: @escaping (String) -> Void) async -> String? {
        guard !listening else { return nil }
        let auth = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard auth == .authorized else { status = "Speech recognition permission is off."; return status }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { status = "Microphone permission is off."; return status }
        guard let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition else {
            status = "On-device speech recognition is not available for this language. Download it in System Settings › Keyboard › Dictation."
            return status
        }
        self.onUtterance = onUtterance
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true   // never Apple's servers
        req.shouldReportPartialResults = true
        request = req
        let input = engine.inputNode
        // Voice processing gives echo cancellation so Thozha's own speech is not transcribed.
        try? input.setVoiceProcessingEnabled(true)
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak req] buf, _ in req?.append(buf) }
        do { engine.prepare(); try engine.start() } catch { input.removeTap(onBus: 0); status = "Microphone could not start: \(error.localizedDescription)"; return status }
        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            Task { @MainActor in self?.handle(result, error) }
        }
        listening = true; status = "Listening (on-device)"
        return nil
    }

    private func handle(_ result: SFSpeechRecognitionResult?, _ error: Error?) {
        if let result {
            let text = result.bestTranscription.formattedString
            if speaking, !text.isEmpty { interruptSpeech() }   // barge-in
            partial = text
            silenceTimer?.invalidate()
            if result.isFinal { commit(); return }
            silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in Task { @MainActor in self?.commit() } }
        } else if error != nil, listening {
            restartRecognition()
        }
    }

    /// End of utterance (silence VAD): deliver, then start a fresh recognition request.
    private func commit() {
        let text = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""
        if !text.isEmpty { onUtterance?(text) }
        restartRecognition()
    }

    private func restartRecognition() {
        guard listening, let cb = onUtterance else { return }
        stop()
        Task { _ = await self.start(onUtterance: cb) }
    }

    func stop() {
        silenceTimer?.invalidate(); silenceTimer = nil
        task?.cancel(); task = nil
        request?.endAudio(); request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        listening = false; status = "Off"
    }

    func speak(_ text: String) {
        let clean = Redactor.redactForUser(text)
        guard !clean.isEmpty else { return }
        let u = AVSpeechUtterance(string: String(clean.prefix(800)))
        u.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier) ?? AVSpeechSynthesisVoice(language: "en-US")
        synth.speak(u)
    }

    func interruptSpeech() { if synth.isSpeaking { synth.stopSpeaking(at: .immediate) } }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { Task { @MainActor in self.speaking = true } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { Task { @MainActor in self.speaking = false } }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { Task { @MainActor in self.speaking = false } }
}

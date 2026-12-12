import Foundation

/// Spec F-VOICE. Gemini Live (official BidiGenerateContent WebSocket API),
/// original implementation from Google's public protocol documentation.
/// Transport only: audio capture/playback lives in the app target.
public final class LiveSession: NSObject, @unchecked Sendable, URLSessionWebSocketDelegate {
    public struct Config: @unchecked Sendable {
        public var model = "models/gemini-3.1-flash-live-preview"
        public var voice = "Puck"
        public var system = ""
        public var tools: [[String: Any]] = []
        public init() {}
        // [String: Any] isn't Sendable; tools are immutable after init.
    }
    public enum Event: Sendable {
        case ready, audio(Data), userText(String), modelText(String), interrupted, turnComplete
        case toolCall(id: String, name: String, args: String), closed(String)
    }

    private let key: String
    public let config: Config
    private var handler: (@Sendable (Event) -> Void)?
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private let lock = NSRecursiveLock()
    private var ready = false
    private var resumeHandle: String?
    private var stats = TransportStats()
    private var inFlight = 0

    public struct TransportStats: Sendable {
        public fileprivate(set) var writtenChunks = 0, writtenBytes = 0, droppedChunks = 0, droppedBytes = 0, sendFailures = 0
        public fileprivate(set) var nativeAudioBytes = 0
    }
    public var onEvent: (@Sendable (Event) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }
    public var isOpen: Bool { lock.withLock { ready } }
    public var resumptionHandle: String? { lock.withLock { resumeHandle } }
    public var transportStats: TransportStats { lock.withLock { stats } }

    public init(key: String, config: Config, resume: String? = nil) {
        self.key = key; self.config = config; resumeHandle = resume
    }

    public func connect() {
        var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: key)]   // required by the WS endpoint; URL is never logged
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let t = s.webSocketTask(with: c.url!)
        t.maximumMessageSize = 16 << 20
        lock.lock(); defer { lock.unlock() }
        guard task == nil else { s.invalidateAndCancel(); return }
        session = s; task = t; ready = false; stats = TransportStats(); inFlight = 0
        t.resume()
        var setup: [String: Any] = [
            "model": config.model,
            "generationConfig": ["responseModalities": ["AUDIO"],
                                 "speechConfig": ["voiceConfig": ["prebuiltVoiceConfig": ["voiceName": config.voice]]]],
            "systemInstruction": ["parts": [["text": config.system]]],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "realtimeInputConfig": ["automaticActivityDetection": ["disabled": false],
                                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS"],
            "sessionResumption": resumeHandle.map { ["handle": $0] } ?? [String: Any](),
            "contextWindowCompression": ["slidingWindow": [String: Any]()],
        ]
        if !config.tools.isEmpty { setup["tools"] = [["functionDeclarations": config.tools]] }
        sendJSON(["setup": setup])
        receive(t)
    }

    public func close() {
        lock.withLock { disconnect() }
    }

    private func disconnect() {
        let t = task, s = session
        task = nil; session = nil; ready = false
        // Count audio that did not receive a local write completion. An
        // in-flight write might have reached the server; neither outcome is
        // provider acknowledgement, so treat it as unconfirmed.
        stats.droppedChunks += pcmQueue.count + (pcmPending.isEmpty ? 0 : 1) + (inFlight > 0 ? 1 : 0)
        stats.droppedBytes += pcmQueue.reduce(pcmPending.count + inFlight) { $0 + $1.count }
        inFlight = 0
        writing = false; pcmQueue.removeAll(); pcmPending.removeAll()
        t?.cancel(with: .normalClosure, reason: nil)
        s?.invalidateAndCancel()
    }

    /// Ordered, bounded audio transport. Microphone buffers (~33 ms) are
    /// coalesced into ~100 ms frames and written one at a time in order.
    /// Audio captured before `setupComplete` is held (up to `maxQueuedBytes`)
    /// and flushed once the session is ready, so the first words are not lost.
    /// Only on sustained overflow is the *oldest* audio discarded, and counted.
    public static let frameBytes = 3_200            // 100 ms @ 16 kHz PCM16
    public static let maxQueuedBytes = 16_000 * 2 * 3   // 3 s
    private var pcmPending = Data()
    private var pcmQueue: [Data] = []
    private var writing = false

    public func sendAudio(_ pcm16k: Data) {
        guard !pcm16k.isEmpty, pcm16k.count.isMultiple(of: 2) else { return }
        lock.lock(); defer { lock.unlock() }
        guard task != nil else { return }
        pcmPending.append(pcm16k)
        while pcmPending.count >= Self.frameBytes {
            pcmQueue.append(pcmPending.prefix(Self.frameBytes))
            pcmPending.removeFirst(Self.frameBytes)
        }
        var queued = pcmQueue.reduce(0) { $0 + $1.count }
        while queued > Self.maxQueuedBytes, !pcmQueue.isEmpty {
            let dropped = pcmQueue.removeFirst().count
            queued -= dropped
            stats.droppedChunks += 1
            stats.droppedBytes += dropped
        }
        pumpAudio()
    }

    /// Must hold `lock`.
    private func pumpAudio() {
        guard ready, !writing, !pcmQueue.isEmpty, let t = task else { return }
        let frame = pcmQueue.removeFirst()
        let msg: [String: Any] = ["realtimeInput": ["audio": ["data": frame.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]]
        guard let d = try? JSONSerialization.data(withJSONObject: msg) else { return }
        writing = true; inFlight = frame.count
        t.send(.string(String(decoding: d, as: UTF8.self))) { [weak self, weak t] error in
            guard let self, let t else { return }
            self.lock.withLock {
                guard self.task === t else { return }
                self.writing = false
                if let error {
                    self.stats.sendFailures += 1
                    self.fail(t, "WebSocket write failed (\((error as NSError).code))")
                    return
                }
                self.inFlight = 0
                self.stats.writtenChunks += 1; self.stats.writtenBytes += frame.count
                self.pumpAudio()
            }
        }
    }

    public var queuedAudioBytes: Int { lock.withLock { pcmQueue.reduce(pcmPending.count) { $0 + $1.count } } }
    public func sendText(_ text: String) {
        sendJSON(["realtimeInput": ["text": text]])
    }
    public func endAudioStream() { sendJSON(["realtimeInput": ["audioStreamEnd": true]]) }
    public func respondTool(id: String, name: String, result: [String: Any]) {
        sendJSON(["toolResponse": ["functionResponses": [["id": id, "name": name, "response": result]]]])
    }

    private func sendJSON(_ o: [String: Any]) {
        lock.lock(); defer { lock.unlock() }
        guard let t = task, let d = try? JSONSerialization.data(withJSONObject: o) else { return }
        t.send(.string(String(decoding: d, as: UTF8.self))) { [weak self, weak t] error in
            guard let self, let t, let error else { return }
            self.lock.withLock {
                guard self.task === t else { return }
                self.stats.sendFailures += 1
                self.fail(t, "WebSocket write failed (\((error as NSError).code))")
            }
        }
    }

    private func receive(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self, weak t] r in
            guard let self, let t else { return }
            self.lock.withLock {
                guard self.task === t else { return }
                switch r {
                case .failure(let e):
                    self.fail(t, "WebSocket read failed (\((e as NSError).code))")
                case .success(let m):
                    let data: Data? = switch m { case .data(let d): d; case .string(let s): Data(s.utf8); @unknown default: nil }
                    if let data { self.handle(data, task: t) }
                    if self.task === t { self.receive(t) }
                }
            }
        }
    }

    private func handle(_ data: Data, task t: URLSessionWebSocketTask) {
        for event in Self.parse(data, resume: &resumeHandle) {
            guard task === t else { return }
            if case .ready = event { ready = true; pumpAudio() }
            if case .audio(let data) = event { stats.nativeAudioBytes += data.count }
            if case .closed(let reason) = event { fail(t, reason); return }
            handler?(event)
        }
    }

    private func fail(_ t: URLSessionWebSocketTask, _ reason: String) {
        guard task === t else { return }
        disconnect()
        handler?(.closed(reason))
    }

    /// Pure parser (unit-tested). Updates the resumption handle when offered.
    public static func parse(_ d: Data, resume: inout String?) -> [Event] {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [Event] = []
        if o["setupComplete"] != nil { out.append(.ready) }
        if let u = o["sessionResumptionUpdate"] as? [String: Any], u["resumable"] as? Bool == true,
           let h = u["newHandle"] as? String, !h.isEmpty { resume = h }
        if let sc = o["serverContent"] as? [String: Any] {
            if sc["interrupted"] as? Bool == true { out.append(.interrupted) }
            if let t = (sc["inputTranscription"] as? [String: Any])?["text"] as? String, !t.isEmpty { out.append(.userText(t)) }
            if let t = (sc["outputTranscription"] as? [String: Any])?["text"] as? String, !t.isEmpty { out.append(.modelText(t)) }
            for p in ((sc["modelTurn"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []) {
                if let b = (p["inlineData"] as? [String: Any])?["data"] as? String, let a = Data(base64Encoded: b) { out.append(.audio(a)) }
            }
            if sc["turnComplete"] as? Bool == true { out.append(.turnComplete) }
        }
        for fc in ((o["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] ?? []) {
            let args = (try? JSONSerialization.data(withJSONObject: fc["args"] ?? [String: Any]())).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            out.append(.toolCall(id: fc["id"] as? String ?? "", name: fc["name"] as? String ?? "", args: args))
        }
        if let g = o["goAway"] { _ = g; out.append(.closed("goAway")) }
        return out
    }

    public func urlSession(_ s: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.withLock { fail(webSocketTask, "WebSocket closed (\(code.rawValue))") }
    }

    /// Lets the user change how Thozha sounds by asking ("use a female voice").
    public static let setVoiceTool: [String: Any] = [
        "name": "set_voice",
        "description": "Change Thozha's own speaking voice, language or style. Never open system settings for this.",
        "parameters": ["type": "OBJECT", "properties": [
            "voice": ["type": "STRING", "description": "Exact prebuilt voice name, if the user named one"],
            "gender": ["type": "STRING", "enum": ["feminine", "masculine"]],
            "language": ["type": "STRING", "enum": ["auto", "english", "tamil", "tanglish"]],
            "style": ["type": "STRING", "enum": ["calm", "friendly", "professional"]]]],
    ]

    /// Function declaration letting voice hand work to the same executors as text.
    public static let delegateTool: [String: Any] = [
        "name": "delegate",
        "description": "Hand an action to Thozha's executors. Use for operating Mac apps (computer), web pages (browser), substantial background work like building or researching (agents), teaching step by step (guide), pointing at a control (show), or explaining an on-screen control without operating it (explain). Returns immediately; work continues in the background.",
        "parameters": ["type": "OBJECT", "properties": [
            "route": ["type": "STRING", "enum": ["computer", "browser", "agents", "guide", "show", "explain"]],
            "objective": ["type": "STRING", "description": "Self-contained task, follow-ups resolved"],
            "app": ["type": "STRING"], "url": ["type": "STRING"]],
            "required": ["route", "objective"]],
    ]
}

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

    let key: String
    public private(set) var config: Config
    public var onEvent: (@Sendable (Event) -> Void)?
    private var task: URLSessionWebSocketTask?
    private var session: URLSession?
    private let l = NSLock()
    public private(set) var isOpen = false
    /// Session resumption handle so reconnects keep the conversation.
    private var resumeHandle: String?

    public init(key: String, config: Config) { self.key = key; self.config = config }

    public func connect() {
        var c = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
        c.queryItems = [URLQueryItem(name: "key", value: key)]   // required by the WS endpoint; URL is never logged
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let t = s.webSocketTask(with: c.url!)
        t.maximumMessageSize = 16 << 20
        l.lock(); session = s; task = t; l.unlock()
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
        receive()
    }

    public func close() {
        l.lock(); let t = task; task = nil; isOpen = false; l.unlock()
        t?.cancel(with: .normalClosure, reason: nil)
    }

    public func sendAudio(_ pcm16k: Data) {
        guard isOpen else { return }
        sendJSON(["realtimeInput": ["audio": ["data": pcm16k.base64EncodedString(), "mimeType": "audio/pcm;rate=16000"]]])
    }
    public func sendText(_ text: String) {
        sendJSON(["realtimeInput": ["text": text]])
    }
    public func endAudioStream() { sendJSON(["realtimeInput": ["audioStreamEnd": true]]) }
    public func respondTool(id: String, name: String, result: [String: Any]) {
        sendJSON(["toolResponse": ["functionResponses": [["id": id, "name": name, "response": result]]]])
    }

    private func sendJSON(_ o: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) else { return }
        l.lock(); let t = task; l.unlock()
        t?.send(.string(s)) { _ in }
    }

    private func receive() {
        l.lock(); let t = task; l.unlock()
        t?.receive { [weak self] r in
            guard let self else { return }
            switch r {
            case .failure(let e):
                self.isOpen = false
                self.onEvent?(.closed(Redactor.redact("\(e.localizedDescription)")))
            case .success(let m):
                let data: Data? = switch m { case .data(let d): d; case .string(let s): Data(s.utf8); @unknown default: nil }
                if let d = data { self.handle(d) }
                self.receive()
            }
        }
    }

    func handle(_ d: Data) {
        for e in Self.parse(d, resume: &resumeHandle) {
            if case .ready = e { isOpen = true }
            onEvent?(e)
        }
    }

    /// Pure parser (unit-tested). Updates the resumption handle when offered.
    public static func parse(_ d: Data, resume: inout String?) -> [Event] {
        guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [] }
        var out: [Event] = []
        if o["setupComplete"] != nil { out.append(.ready) }
        if let u = o["sessionResumptionUpdate"] as? [String: Any], u["resumable"] as? Bool == true,
           let h = u["newHandle"] as? String { resume = h }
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
        isOpen = false
        onEvent?(.closed("closed \(code.rawValue) \(Redactor.redact(reason.map { String(decoding: $0, as: UTF8.self) } ?? ""))"))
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
        "description": "Hand an action to Thozha's executors. Use for operating Mac apps (computer), web pages (browser), substantial background work like building or researching (agents), teaching step by step (guide), or pointing at a control (show). Returns immediately; work continues in the background.",
        "parameters": ["type": "OBJECT", "properties": [
            "route": ["type": "STRING", "enum": ["computer", "browser", "agents", "guide", "show"]],
            "objective": ["type": "STRING", "description": "Self-contained task, follow-ups resolved"],
            "app": ["type": "STRING"], "url": ["type": "STRING"]],
            "required": ["route", "objective"]],
    ]
}

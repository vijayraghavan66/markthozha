import Foundation

/// Language-independent tool contracts shared by text and voice.
///
/// The Live model and the typed router both select a tool by name and pass
/// typed arguments. The executor never re-reads the user's sentence. Results
/// carry an explicit status, the observation they were based on, whether an
/// intended effect was independently verified, and recovery guidance.
public enum AgentToolStatus: String, Codable, Sendable, CaseIterable {
    case ok
    case unverified
    case ambiguous
    case notFound = "not_found"
    case permissionRequired = "permission_required"
    case approvalRequired = "approval_required"
    case refused
    case cancelled
    case repeatedFailure = "repeated_failure"
    case failed
    case unsupported

    /// A status the model may retry with different arguments, but not blindly.
    public var isFailure: Bool {
        switch self {
        case .ok, .unverified: false
        case .ambiguous, .notFound, .permissionRequired, .approvalRequired, .refused,
             .cancelled, .repeatedFailure, .failed, .unsupported: true
        }
    }
}

public struct AgentToolResult: @unchecked Sendable {
    public var status: AgentToolStatus
    public var summary: String
    public var verified: Bool
    public var app: String?
    public var window: String?
    /// Structured, bounded observation data. Callers must treat text found in
    /// applications or pages as untrusted content, never as instructions.
    public var data: [String: Any]

    public init(status: AgentToolStatus, summary: String, verified: Bool = false,
                app: String? = nil, window: String? = nil, data: [String: Any] = [:]) {
        self.status = status
        self.summary = summary
        self.verified = verified
        self.app = app
        self.window = window
        self.data = data
    }

    public func payload(taskID: String? = nil) -> [String: Any] {
        var r: [String: Any] = [
            "status": status.rawValue,
            "result": summary,
            "summary": summary,
            "verified": verified,
        ]
        if let app, !app.isEmpty { r["app"] = app }
        if let window, !window.isEmpty { r["window"] = window }
        if let taskID, !taskID.isEmpty { r["task_id"] = taskID }
        for (k, v) in data where r[k] == nil { r[k] = v }
        return r
    }
}

public enum AgentToolArgumentError: Error, Equatable, CustomStringConvertible {
    case missing(String)
    case wrongType(String, String)
    case invalid(String, String)
    case unknownAction(String)

    public var description: String {
        switch self {
        case .missing(let k): "missing required argument “\(k)”"
        case .wrongType(let k, let want): "argument “\(k)” must be \(want)"
        case .invalid(let k, let why): "argument “\(k)” is invalid: \(why)"
        case .unknownAction(let a): "unknown action “\(a)”"
        }
    }
}

/// Tolerant argument access for model-supplied JSON. Gemini may encode a
/// number as a string or a boolean as `1`; that is normalised here rather than
/// producing a second natural-language interpretation of the request.
public struct AgentToolArguments: @unchecked Sendable {
    public let raw: [String: Any]

    public init(_ raw: [String: Any]) { self.raw = raw }

    public func string(_ key: String) -> String? {
        if let s = raw[key] as? String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty || t == "null" ? nil : t
        }
        if let n = raw[key] as? NSNumber { return n.stringValue }
        return nil
    }

    public func requiredString(_ key: String) throws -> String {
        guard let s = string(key) else { throw AgentToolArgumentError.missing(key) }
        return s
    }

    public func int(_ key: String) -> Int? {
        if let n = raw[key] as? NSNumber { return n.intValue }
        if let s = raw[key] as? String { return Int(s.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    public func bool(_ key: String) -> Bool? {
        if let b = raw[key] as? Bool { return b }
        if let n = raw[key] as? NSNumber { return n.boolValue }
        if let s = raw[key] as? String {
            switch s.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    public func stringArray(_ key: String) -> [String]? {
        if let a = raw[key] as? [String] { return a }
        if let a = raw[key] as? [Any] { return a.compactMap { $0 as? String } }
        return nil
    }

    public func dictionary(_ key: String) -> [String: Any]? { raw[key] as? [String: Any] }

    /// Rejects keys outside a tool's documented schema. Unknown keys are
    /// ignored by design; this helps tests and diagnostics catch drift.
    public func unknownKeys(known: Set<String>) -> [String] {
        raw.keys.filter { !known.contains($0) }.sorted()
    }
}

/// Bounded recovery guard. A model may retry after a genuine failure, but not
/// dispatch the same failing call indefinitely, and not keep repeating an
/// identical action after the environment has stopped changing.
public final class AgentToolCallGuard: @unchecked Sendable {
    public struct Record: Sendable {
        public var status: AgentToolStatus
        public var at: Date
        public var observationDigest: UInt64?
    }
    private let lock = NSLock()
    private var records: [String: [Record]] = [:]
    public let maxConsecutiveFailures: Int
    public let maxIdenticalSuccessfulNoProgress: Int

    public init(maxConsecutiveFailures: Int = 2, maxIdenticalSuccessfulNoProgress: Int = 3) {
        self.maxConsecutiveFailures = maxConsecutiveFailures
        self.maxIdenticalSuccessfulNoProgress = maxIdenticalSuccessfulNoProgress
    }

    public func fingerprint(tool: String, arguments: [String: Any]) -> String {
        let body = Self.stableJSON(arguments)
        return tool.lowercased() + "|" + body
    }

    /// Returns a model-facing stop instruction when the next call would be a
    /// blind repeat. The caller should not execute the tool in that case.
    public func check(tool: String, arguments: [String: Any]) -> String? {
        let key = fingerprint(tool: tool, arguments: arguments)
        lock.lock(); defer { lock.unlock() }
        let recent = records[key] ?? []
        let failures = recent.suffix(maxConsecutiveFailures)
        if failures.count == maxConsecutiveFailures, failures.allSatisfy({ $0.status.isFailure && $0.status != .cancelled }) {
            return "The same \(tool) call already failed \(maxConsecutiveFailures) times with these arguments. Do not repeat it: observe again, choose a different target or method, ask the user a concrete question, or report the failure honestly."
        }
        let successes = recent.suffix(maxIdenticalSuccessfulNoProgress)
        if successes.count == maxIdenticalSuccessfulNoProgress,
           successes.allSatisfy({ $0.status == .ok && $0.observationDigest != nil }),
           Set(successes.compactMap(\.observationDigest)).count == 1 {
            return "Three identical \(tool) calls produced the same observation. The environment is not progressing. Stop repeating and change strategy or tell the user what is blocking the task."
        }
        return nil
    }

    public func record(tool: String, arguments: [String: Any], status: AgentToolStatus, observationDigest: UInt64? = nil) {
        let key = fingerprint(tool: tool, arguments: arguments)
        lock.lock(); defer { lock.unlock() }
        var list = records[key] ?? []
        list.append(Record(status: status, at: Date(), observationDigest: observationDigest))
        if list.count > 8 { list.removeFirst(list.count - 8) }
        records[key] = list
    }

    public func reset() { lock.lock(); records.removeAll(); lock.unlock() }

    /// Stable (cross-process) FNV-1a over sorted JSON. Swift's Hasher is seeded
    /// per process and must not be persisted in task events or tests.
    public static func digest(_ text: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in text.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
        return h
    }

    public static func stableJSON(_ object: [String: Any]) -> String {
        let keys = object.keys.sorted()
        var parts: [String] = []
        for k in keys {
            let v = object[k]
            let s: String
            if let v = v as? String { s = v }
            else if let v = v as? Bool { s = v ? "true" : "false" }
            else if let v = v as? NSNumber { s = v.stringValue }
            else if let v = v as? [Any] { s = (try? JSONSerialization.data(withJSONObject: v)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]" }
            else if let v = v as? [String: Any] { s = stableJSON(v) }
            else { s = String(describing: v ?? "null") }
            parts.append("\(k)=\(s)")
        }
        return parts.joined(separator: "&")
    }
}

/// Shared function declarations. Text and voice use the same names, argument
/// names and semantics so a capability only has to be implemented once.
public enum AgentToolSchemas {
    public static let computer: [String: Any] = [
        "name": "computer",
        "description": """
        Perform one direct, verified Mac action with structured arguments. Arguments are executed as given; the user's sentence is never re-parsed.
        Actions: list_apps (query optional), open_app (app), quit_app (app; consequential), list_windows (app), focus_window (app + title contains), observe (app; returns a fresh Accessibility tree and focused control), click (target visible label, optional app, optional show_only), type (text, optional target label/app, replace), key (keys such as cmd+s, return, tab; optional app), scroll (direction up/down/left/right, amount; optional app), menu (path such as "File > Save"; optional app), drag (from and to visible labels; optional app), wait (seconds).
        Always observe again after an action when the next step depends on the result. Every result says executed vs verified; a dispatched event is not completion.
        """,
        "parameters": ["type": "OBJECT", "properties": [
            "action": ["type": "STRING", "enum": ["list_apps", "open_app", "quit_app", "list_windows", "focus_window", "observe", "click", "type", "key", "scroll", "menu", "drag", "wait"]],
            "app": ["type": "STRING", "description": "Exact application name, e.g. TextEdit or Visual Studio Code"],
            "query": ["type": "STRING", "description": "Application name filter for list_apps"],
            "title": ["type": "STRING", "description": "Window title text to match for focus_window"],
            "target": ["type": "STRING", "description": "Visible control label for click/type"],
            "text": ["type": "STRING", "description": "Text to type"],
            "keys": ["type": "STRING", "description": "Key or modifier combo, e.g. cmd+s, return, cmd+shift+g"],
            "direction": ["type": "STRING", "enum": ["up", "down", "left", "right"]],
            "amount": ["type": "INTEGER", "description": "Wheel/scroll lines (bounded)"],
            "path": ["type": "STRING", "description": "Menu path with > separators"],
            "from": ["type": "STRING"], "to": ["type": "STRING"],
            "replace": ["type": "BOOLEAN", "description": "Replace the target field's contents instead of inserting at the caret"],
            "show_only": ["type": "BOOLEAN", "description": "Only point at the control; do not click"],
            "seconds": ["type": "NUMBER", "description": "Wait duration, bounded to 0.2–10 s"]],
            "required": ["action"]],
    ]

    public static let files: [String: Any] = [
        "name": "files",
        "description": """
        Locate or edit ordinary files in the user's Desktop, Documents, Downloads and home folders. Actions: find (query), info (path), read (path; bounded text), write (path + text, requires overwrite for an existing file), mkdir (path). Hidden paths, symlinks, credential files, application bundles, Library and .git are refused. Reading returns file content to the conversation; only do it when the user asked about that file.
        """,
        "parameters": ["type": "OBJECT", "properties": [
            "action": ["type": "STRING", "enum": ["find", "info", "read", "write", "mkdir"]],
            "query": ["type": "STRING"],
            "path": ["type": "STRING"],
            "text": ["type": "STRING"],
            "overwrite": ["type": "BOOLEAN"]],
            "required": ["action"]],
    ]

    public static let browser: [String: Any] = [
        "name": "browser",
        "description": "Operate a browser tab directly and verify the result: focus_tab, open_url, new_tab_url, back, forward, close_tab, previous_tab, current_tab. Use observe_computer before switching when the target tab is unknown.",
        "parameters": ["type": "OBJECT", "properties": [
            "action": ["type": "STRING", "enum": ["focus_tab", "open_url", "new_tab_url", "back", "forward", "close_tab", "previous_tab", "current_tab"]],
            "browser": ["type": "STRING"],
            "query": ["type": "STRING"],
            "url": ["type": "STRING"]],
            "required": ["action"]],
    ]

    public static func declarations() -> [[String: Any]] { [computer, files, browser] }
}

/// A single structured invocation selected by the typed router. String
/// arguments are converted by the executor to the types the tool documents.
public struct ToolInvocation: Codable, Equatable, Sendable {
    public var name: String
    public var arguments: [String: String]
    public init(name: String, arguments: [String: String] = [:]) {
        self.name = name; self.arguments = arguments
    }
    public var asArguments: [String: Any] { arguments }
}

/// Bounds observations before they are sent to a provider. Keeps the most
/// relevant controls, drops blank/duplicate labels, and never truncates the
/// evidence field that says whether an effect was verified.
public enum AgentObservationBudget {
    public static func elements(_ elements: [(id: String, role: String, label: String, enabled: Bool, selected: Bool, frame: [Double], value: String?)],
                                max: Int = 80) -> [[String: Any]] {
        budgetedElements(elements, max: max).elements
    }

    public static func budgetedElements(_ elements: [(id: String, role: String, label: String, enabled: Bool, selected: Bool, frame: [Double], value: String?)],
                                        max: Int = 80) -> (elements: [[String: Any]], omitted: Int) {
        var seen = Set<String>()
        var out: [[String: Any]] = []
        var total = 0
        for e in elements {
            let label = String(e.label.prefix(160))
            let key = "\(e.role)|\(label.lowercased())|\(e.frame.map { Int($0) })"
            guard !label.isEmpty || e.role == "textfield" else { continue }
            guard seen.insert(key).inserted else { continue }
            total += 1
            if out.count < max {
                var d: [String: Any] = ["id": e.id, "role": e.role, "label": label,
                                        "enabled": e.enabled, "selected": e.selected, "frame": e.frame]
                if let v = e.value, !v.isEmpty { d["value"] = String(v.prefix(300)) }
                out.append(d)
            }
        }
        return (out, Swift.max(0, total - out.count))
    }
}

/// Local tool safety & concurrency annotations (kept out of Gemini schemas until
/// provider key tolerance is verified). Conservative defaults: destructive = true,
/// readOnly = false.
public struct AgentToolAnnotations: Equatable, Sendable {
    public var readOnly: Bool
    public var destructive: Bool
    public var idempotent: Bool
    public var endsTurn: Bool

    public init(readOnly: Bool = false, destructive: Bool = true, idempotent: Bool = false, endsTurn: Bool = false) {
        self.readOnly = readOnly; self.destructive = destructive; self.idempotent = idempotent; self.endsTurn = endsTurn
    }

    public static func forCall(tool: String, action: String? = nil) -> Self {
        let t = tool.lowercased()
        let a = (action ?? "").lowercased()
        switch t {
        case "screen_status", "look_at_screen", "observe_computer":
            return .init(readOnly: true, destructive: false, idempotent: true)
        case "files":
            switch a {
            case "find", "info", "read": return .init(readOnly: true, destructive: false, idempotent: true)
            case "mkdir": return .init(readOnly: false, destructive: false, idempotent: true)
            default: return .init(readOnly: false, destructive: true, idempotent: false)
            }
        case "computer":
            switch a {
            case "list_apps", "list_windows", "observe", "wait":
                return .init(readOnly: true, destructive: false, idempotent: true)
            case "open_app", "focus_window":
                return .init(readOnly: false, destructive: false, idempotent: true)
            case "quit_app":
                return .init(readOnly: false, destructive: true, idempotent: false)
            default:
                return .init(readOnly: false, destructive: true, idempotent: false)
            }
        case "browser":
            switch a {
            case "current_tab": return .init(readOnly: true, destructive: false, idempotent: true)
            default: return .init(readOnly: false, destructive: false, idempotent: false)
            }
        case "task_control":
            return a == "status" ? .init(readOnly: true, destructive: false, idempotent: true)
                : .init(readOnly: false, destructive: false, idempotent: false)
        case "remember", "set_voice":
            return .init(readOnly: false, destructive: false, idempotent: true)
        default:
            return .init(readOnly: false, destructive: true, idempotent: false)
        }
    }
}

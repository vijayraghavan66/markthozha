import Foundation

/// Spec F-INTENT. Natural-language routing without command prefixes.
/// One model call either answers conversationally or hands the request to the
/// right executor. Memory requests are classified locally (no model call).
public enum Route: String, Codable, Sendable, CaseIterable {
    case chat, computer, browser, agents, guide, show, explain, coding, task
}

public struct RoutedIntent: Codable, Equatable, Sendable {
    public var route: Route
    public var reply: String
    public var objective: String
    public var app: String?
    public var url: String?
    /// Structured Mac action chosen by the model (`open_app`, `open_folder`, `calculate`) with its
    /// exact arguments. When present the runtime executes these arguments and never re-parses the sentence.
    public var action: [String: String]?
    public init(route: Route, reply: String = "", objective: String = "", app: String? = nil, url: String? = nil,
                action: [String: String]? = nil) {
        self.route = route; self.reply = reply; self.objective = objective; self.app = app; self.url = url
        self.action = action
    }

    /// The router chooses a capability and may provide a concise interpretation,
    /// but computer execution remains bound to the complete latest user request.
    /// Follow-up references are preserved here and resolved later by task history.
    public func executionObjective(originalRequest: String) -> String {
        let original = originalRequest.trimmingCharacters(in: .whitespacesAndNewlines)
        return route == .computer && !original.isEmpty ? original : objective
    }
}

public struct IntentRouter: Sendable {
    let provider: ReasoningProvider
    public init(provider: ReasoningProvider) { self.provider = provider }

    public static func system(identity: String, runningApps: [String], memory: String) -> String {
        """
        \(identity)
        You route the user's latest message. Reply with JSON only:
        {"route":"chat|computer|browser|coding|agents|task|guide|show|explain","reply":"text for the user","objective":"self-contained task","app":"exact running app name or null","url":"https://… or null","action":null or {"name":"open_app|open_folder|calculate|files|computer","app":"exact app name","folder":"exact folder name only","parent":"Desktop|Documents|Downloads or null","expression":"digits and + - * / ( ) . only","action":"for files: find|info|read|write|mkdir; for computer: list_apps|open_app|quit_app|list_windows|focus_window|observe|click|type|key|scroll|menu|drag","query":"search text","path":"file/folder path or menu path","text":"file content or text to type","overwrite":"true|false","title":"window title","target":"control label","keys":"key combo","from":"drag source","to":"drag target"}}
        "action" is set ONLY for a direct, simple Mac or file action the user wants now: open_app, open_folder, calculate, files (find/info/read/write/mkdir in Desktop, Documents, Downloads, home), or computer (direct Mac action like list_apps, quit_app, list_windows, focus_window, drag). Use action {"name":"files","action":"read|write|find|mkdir","path":"..."} when the user asks to read, write, find, or create a file/folder. Use action {"name":"computer","action":"quit_app","app":"..."} when the user asks to close or quit an app. Never use open_app when the user also asked to calculate an expression—use calculate instead. Put the arguments exactly as the user meant them, in any language, with no descriptive words. For multi-step UI workflows or everything else leave action null.
        Routes:
        - chat: conversation, questions, explanations you can answer directly. Put the full answer in reply.
        - computer: the user wants you to operate a Mac app (click, type, menus, change settings in an app). Thozha does it.
        - Preserve any explicitly named application exactly in both `app` and `objective`; never silently replace it. If the name is missing or the requested task conflicts with that app's role, ask a concise clarification before dispatch.
        - browser: open/search/read a web page or operate a website.
        - When the user names a browser and asks about a page, tab, website, form, link or webpage control, route browser and set app to that browser. Use computer for native browser chrome, browser settings, or macOS controls.
        - coding: build a software project/app/website/script, fix a bug, add a feature, improve or explain code in a project. A real coding agent edits files in a project folder.
        - task: ask about, stop, cancel, continue or preview running/previous background work ("what is the coding agent doing", "stop that", "continue").
        - agents: in-depth research, documents, multi-part non-code deliverables.
        - Brief creative requests (for example, a joke, greeting or short translation) are conversational. Answer directly; do not search for existing jokes or delegate unless the user asked for research, sources or a deliverable.
        - guide: the user wants to be taught step by step how to do something themselves.
        - show: the user wants you to point at where something is without doing it.
        - explain: the user asks what an on-screen control does; point to it and explain without operating it.
        For non-chat routes, reply is one short acknowledgement and objective must resolve follow-ups like "do that again" or "the other one" using the conversation. Never claim a task finished.
        Running apps: \(runningApps.joined(separator: ", "))
        Reply in the user's language (English, Tamil or Tanglish as they use it).
        \(memory)
        """
    }

    public func route(history: String, identity: String, runningApps: [String], memory: String) async throws -> (RoutedIntent, ModelReply) {
        let r = try await provider.complete(system: Self.system(identity: identity, runningApps: runningApps, memory: memory),
                                            user: history, effort: "low")
        return (try Self.decode(r.text), r)
    }

    /// Streaming variant: `onChatText` receives the growing chat reply while the
    /// router JSON is still arriving (only once the route is known to be chat).
    public func routeStreaming(history: String, identity: String, runningApps: [String], memory: String,
                               onChatText: @escaping @Sendable (String) -> Void) async throws -> (RoutedIntent, ModelReply) {
        guard let sp = provider as? StreamingProvider else {
            return try await route(history: history, identity: identity, runningApps: runningApps, memory: memory)
        }
        let buf = StreamBuffer()
        let r = try await sp.stream(system: Self.system(identity: identity, runningApps: runningApps, memory: memory),
                                    user: history, effort: "low") { d in
            if let t = PartialReply.extract(buf.append(d)) { onChatText(t) }
        }
        return (try Self.decode(r.text), r)
    }

    /// Tolerant decode: malformed JSON becomes a plain chat reply (never an action).
    public static func decode(_ text: String) throws -> RoutedIntent {
        if let s = text.firstIndex(of: "{"), let e = text.lastIndex(of: "}"),
           let obj = try? JSONSerialization.jsonObject(with: Data(text[s...e].utf8)) as? [String: Any] {
            let route = Route(rawValue: (obj["route"] as? String ?? "chat").lowercased()) ?? .chat
            let str: (String) -> String? = { k in (obj[k] as? String).flatMap { $0.isEmpty || $0 == "null" ? nil : $0 } }
            var i = RoutedIntent(route: route, reply: str("reply") ?? "", objective: str("objective") ?? "", app: str("app"), url: str("url"))
            if i.route != .chat && i.objective.isEmpty { i.route = .chat }
            if let u = i.url, !(u.hasPrefix("https://") || u.hasPrefix("http://")) { i.url = nil }
            if let a = obj["action"] as? [String: Any] {
                var fields: [String: String] = [:]
                for (k, v) in a {
                    if let s = v as? String, !s.isEmpty, s != "null" { fields[k] = s }
                    else if let b = v as? Bool { fields[k] = b ? "true" : "false" }
                    else if let n = v as? NSNumber { fields[k] = n.stringValue }
                }
                let name = fields["name"] ?? ""
                let allowed = ["open_app", "open_folder", "calculate", "files", "computer"]
                if allowed.contains(name) { i.action = fields; if i.route == .chat { i.route = .computer } }
            }
            return i
        }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw ProviderError.malformed }
        return RoutedIntent(route: .chat, reply: t)
    }
}

public enum Identity {
    public static func block(name: String) -> String {
        "You are \(name), a personal macOS assistant developed and maintained by Vijay Raghavan P. Conversation and voice run on Google Gemini; delegated reasoning runs on OpenAI or Gemini models through the user's own API keys. Be concise."
    }
}

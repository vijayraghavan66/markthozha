import Foundation

/// ObjectiveEngine adapter for paired browser operations. All reasoning and verification
/// stay in the shared engine; the adapter only transports bounded browser facts.
public final class BrowserExtensionEnvironment: DesktopEnvironment, @unchecked Sendable {
    private let broker: BrowserCommandBroker
    private let taskID: String
    private let objective: String
    private let browserName: String
    private let allowedOrigin: String?
    private let includeTabs: Bool
    private let lock = NSLock()
    private var tabID: String?
    private var documentToken: String?

    public init(broker: BrowserCommandBroker, taskID: String, objective: String = "", browserName: String = "Browser",
                allowedOrigin: String? = nil) {
        self.broker = broker; self.taskID = taskID; self.objective = String(objective.prefix(512))
        self.browserName = String(browserName.prefix(80))
        self.allowedOrigin = allowedOrigin
        self.includeTabs = allowedOrigin == nil && Self.needsTabMetadata(objective)
    }

    static func needsTabMetadata(_ objective: String) -> Bool {
        objective.range(of: #"\b(?:switch|select|choose|activate|list|show|find|close|which)\b.{0,60}\b(?:tab|tabs)\b|\b(?:other|another|previous|next|first|last|existing|named|titled)\s+tabs?\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    public func observe(app: String?) async throws -> Observation {
        var payload: [String: NativeBridgeJSON] = ["query": .string(String(objective.prefix(80)))]
        if let tabID = lock.withLock({ self.tabID }), let number = Double(tabID) { payload["tabId"] = .number(number) }
        if includeTabs { payload["includeTabs"] = .bool(true) }
        let result = try await broker.perform(taskID: taskID, method: "observe", payload: payload)
        guard case .object(let object) = result,
              case .string(let title)? = object["title"],
              case .string(let url)? = object["url"],
              case .string(let token)? = object["documentToken"],
              let rawTab = Self.tabString(object["tabId"]),
              case .array(let rawElements)? = object["elements"] else { throw BrowserEnvironmentError.malformed }
        if let allowedOrigin, URL(string: url)?.origin != allowedOrigin { throw BrowserEnvironmentError.outsideAcceptanceOrigin }
        lock.withLock { tabID = rawTab; documentToken = token }
        var elements: [UIElement] = []
        for item in rawElements {
            guard case .object(let e) = item,
                  case .string(let id)? = e["id"], case .string(let role)? = e["role"],
                  case .string(let label)? = e["label"] else { continue }
            let disabled: Bool = { if case .bool(let b)? = e["disabled"] { return b }; return false }()
            let selected: Bool = { if case .bool(let b)? = e["selected"] { return b }; return false }()
            var frame = [Double](repeating: 0, count: 4)
            if case .object(let b)? = e["bounds"] {
                frame = ["x", "y", "width", "height"].map { k in if case .number(let n)? = b[k] { return n }; return 0 }
            }
            elements.append(UIElement(id: id, role: role, label: label, enabled: !disabled, selected: selected, frame: frame))
        }
        if case .string(let text)? = object["text"], !text.isEmpty {
            elements.append(UIElement(id: "browser-page-text", role: "statictext", label: String(text.prefix(12_000))))
        }
        if !url.isEmpty { elements.append(UIElement(id: "browser-page-url", role: "statictext", label: String(url.prefix(1000)))) }
        if includeTabs, case .array(let tabs)? = object["tabs"] {
            for item in tabs {
                guard case .object(let tab) = item, case .number(let id)? = tab["tabId"],
                      case .string(let tabTitle)? = tab["title"] else { continue }
                let tabURL: String = { if case .string(let value)? = tab["url"] { return value }; return "" }()
                let active: Bool = { if case .bool(let value)? = tab["active"] { return value }; return false }()
                elements.append(UIElement(id: "tab-\(Int(id))", role: "browser-tab", label: tabURL.isEmpty ? tabTitle : "\(tabTitle) · \(tabURL)", selected: active))
            }
        }
        return Observation(app: browserName, window: String(title.prefix(240)), elements: elements)
    }

    /// Creates an explicitly requested active tab without observing the page
    /// that was active beforehand. This avoids requiring existing-site access
    /// just to open a user-requested destination.
    public func openNewTab(_ url: URL) async throws -> Bool {
        guard let safe = Self.webURL(url.absoluteString) else { throw BrowserEnvironmentError.malformed }
        if let allowedOrigin, safe.origin != allowedOrigin { throw BrowserEnvironmentError.outsideAcceptanceOrigin }
        let reply = try await broker.perform(taskID: taskID, method: "openTab", payload: ["url": .string(safe.absoluteString)])
        guard case .object(let result) = reply, case .bool(true)? = result["confirmed"],
              let newTab = Self.tabString(result["tabId"]) else { return false }
        lock.withLock { tabID = newTab; documentToken = nil }
        return true
    }

    public func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        guard let currentTab = lock.withLock({ tabID }), let token = lock.withLock({ documentToken }) else { return false }
        if step.action == "open_tab" {
            guard let url = Self.webURL(step.target) else { return false }
            if let allowedOrigin, url.origin != allowedOrigin { return false }
            let result = try await broker.perform(taskID: taskID, method: "openTab", payload: ["url": .string(url.absoluteString)])
            guard case .object(let resultObject) = result, case .bool(true)? = resultObject["confirmed"],
                  let newTab = Self.tabString(resultObject["tabId"]) else { return false }
            lock.withLock { tabID = newTab; documentToken = nil }
            return true
        }
        if step.action == "activate_tab" {
            guard allowedOrigin == nil else { return false }
            guard element?.role == "browser-tab", let idText = element?.id.dropFirst(4), let id = Double(idText) else { return false }
            let reply = try await broker.perform(taskID: taskID, method: "activateTab", payload: ["tabId": .number(id)])
            guard case .object(let result) = reply, case .bool(true)? = result["confirmed"] else { return false }
            lock.withLock { tabID = String(Int(id)); documentToken = nil }
            return true
        }
        if step.action == "navigate" {
            guard let url = Self.webURL(step.target),
                  let tabNumber = Double(currentTab) else { return false }
            if let allowedOrigin, url.origin != allowedOrigin { return false }
            let result = try await broker.perform(taskID: taskID, method: "navigate",
                                                  payload: ["tabId": .number(tabNumber), "url": .string(url.absoluteString)])
            guard case .object(let resultObject) = result, case .bool(true)? = resultObject["confirmed"] else { return false }
            return true
        }
        if step.action == "scroll" && element == nil {
            let delta = step.text == "up" ? "-500" : "500"
            let payload: [String: NativeBridgeJSON] = [
                "tabId": .number(Double(currentTab) ?? -1), "documentToken": .string(token),
                "action": .object(["action": .string("scroll"), "targetId": .string("__page__"), "value": .string(delta)])
            ]
            let reply = try await broker.perform(taskID: taskID, method: "act", payload: payload)
            guard case .object(let result) = reply, case .bool(true)? = result["dispatched"] else { return false }
            return true
        }
        guard let element else { return false }
        let action: String
        var value: String?
        switch step.action {
        case "press", "click": action = "click"
        case "type": action = "fill"; value = step.text
        case "scroll": action = "scroll"; value = step.text == "up" ? "-500" : "500"
        default: return false
        }
        var command: [String: NativeBridgeJSON] = [
            "tabId": .number(Double(currentTab) ?? -1), "documentToken": .string(token),
            "action": .object(["action": .string(action), "targetId": .string(element.id)])
        ]
        if let value { command["action"] = .object(["action": .string(action), "targetId": .string(element.id), "value": .string(value)]) }
        let reply = try await broker.perform(taskID: taskID, method: "act", payload: command)
        guard case .object(let result) = reply, case .bool(true)? = result["dispatched"] else { return false }
        return true
    }

    private static func tabString(_ value: NativeBridgeJSON?) -> String? {
        switch value { case .number(let n): return n.isFinite && n >= 0 && n.rounded() == n ? String(Int(n)) : nil
        case .string(let s): return s
        default: return nil }
    }

    private static func webURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

public enum BrowserEnvironmentError: Error { case malformed, outsideAcceptanceOrigin }

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T { lock(); defer { unlock() }; return body() }
}

private extension URL {
    var origin: String? {
        guard let scheme = scheme?.lowercased(), let host = host?.lowercased(), !host.isEmpty,
              ["http", "https"].contains(scheme), user == nil, password == nil else { return nil }
        let portPart = port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(portPart)"
    }
}

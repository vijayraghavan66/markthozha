import Foundation

/// ObjectiveEngine adapter for paired browser operations. All reasoning and verification
/// stay in the shared engine; the adapter only transports bounded browser facts.
public final class BrowserExtensionEnvironment: DesktopEnvironment, @unchecked Sendable {
    private let broker: BrowserCommandBroker
    private let taskID: String
    private let objective: String
    private let browserName: String
    private let allowedOrigin: String?
    private let sensitiveFixtureOrigin = "http://127.0.0.1:18766"
    private let includeTabs: Bool
    private let lock = NSLock()
    private var tabID: String?
    private var documentToken: String?
    private var observationToken: String?
    private var tabActivatedForTask = false
    private var authorizedFixtureTabIDs = Set<String>()

    public init(broker: BrowserCommandBroker, taskID: String, objective: String = "", browserName: String = "Browser",
                allowedOrigin: String? = nil) {
        self.broker = broker; self.taskID = taskID; self.objective = String(objective.prefix(512))
        self.browserName = String(browserName.prefix(80))
        self.allowedOrigin = allowedOrigin
        self.includeTabs = Self.needsTabMetadata(objective)
            && (allowedOrigin == nil || allowedOrigin == "http://127.0.0.1:18766")
    }

    static func needsTabMetadata(_ objective: String) -> Bool {
        if objective.range(of: #"\bopen\b.{0,60}\bnew\s+tab\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        return objective.range(of: #"\b(?:switch|select|choose|activate|list|show|find|close|open|which|go\s+to)\b.{0,60}\b(?:tab|tabs)\b|\b(?:other|another|previous|next|first|last|existing|named|titled)\s+tabs?\b"#,
                               options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func explicitAllTabsRequest(_ objective: String) -> Bool {
        objective.range(of: #"\b(?:list|show)\s+(?:all\s+)?(?:open\s+)?tabs?\b|\b(?:all|every)\s+(?:open\s+)?tabs?\b|\bwhich\s+tabs?\s+(?:are|do)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func explicitCurrentTabRequest(_ objective: String) -> Bool {
        objective.range(of: #"\b(?:current|this|active)\s+tab\b|\bwhat\s+tab\s+am\s+i\s+on\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Defense-in-depth: even if an extension returns a wider tab list, only explicitly
    /// requested current/all tabs, relative neighbors, or objective-matching tabs
    /// enter the observation that can reach Gemini or diagnostics.
    static func shouldExposeTabMetadata(title: String, url: String, active: Bool, objective: String) -> Bool {
        if explicitAllTabsRequest(objective) || (active && explicitCurrentTabRequest(objective)) { return true }
        let q = objective.lowercased()
        if !active, q.range(of: #"\b(?:previous|prior|next|first|last|other|another)\s+tabs?\b"#,
                            options: .regularExpression) != nil { return true }
        let ignored: Set<String> = ["switch", "select", "choose", "activate", "list", "show", "find", "close", "open",
                                    "which", "tab", "tabs", "the", "a", "an", "my", "to", "for", "me", "please",
                                    "with", "has", "contains", "named", "called", "titled", "in", "on", "and", "then"]
        let terms = q.split { !$0.isLetter && !$0.isNumber }
            .map(String.init).filter { $0.count >= 3 && !ignored.contains($0) }
        guard !terms.isEmpty else { return false }
        let candidate = (title + " " + url).lowercased()
        return terms.contains { candidate.contains($0) }
    }

    public func observe(app: String?) async throws -> Observation {
        // Keep the full bounded objective for tab-target narrowing; the service
        // worker separately truncates the page-text relevance query to 80 chars.
        var payload: [String: NativeBridgeJSON] = ["query": .string(String(objective.prefix(512)))]
        if allowedOrigin == sensitiveFixtureOrigin { payload["sensitiveFixtureOrigin"] = .string(sensitiveFixtureOrigin) }
        let excludedDomains = Self.excludedDomainTokens
        if !excludedDomains.isEmpty { payload["excludedDomains"] = .array(excludedDomains.map(NativeBridgeJSON.string)) }
        if includeTabs && !lock.withLock({ tabActivatedForTask }) {
            let result = try await broker.perform(taskID: taskID, method: "listTabs", payload: payload)
            guard case .object(let object) = result, case .array(let rawTabs)? = object["tabs"] else {
                throw BrowserEnvironmentError.malformed
            }
            let generation = UUID().uuidString
            var elements: [UIElement] = []
            var nonActiveCount = 0
            let maxNonActive = Self.explicitAllTabsRequest(objective) ? 100 : 4
            lock.withLock { authorizedFixtureTabIDs.removeAll() }
            for item in rawTabs {
                guard case .object(let tab) = item, case .number(let id)? = tab["tabId"],
                      case .string(let tabTitle)? = tab["title"] else { continue }
                let tabURL: String = { if case .string(let value)? = tab["url"] { return value }; return "" }()
                let active: Bool = { if case .bool(let value)? = tab["active"] { return value }; return false }()
                if let allowedOrigin, URL(string: tabURL)?.origin != allowedOrigin { continue }
                let authorizedFixture = allowedOrigin == sensitiveFixtureOrigin && URL(string: tabURL)?.origin == sensitiveFixtureOrigin
                guard authorizedFixture || !BrowserPrivacyPolicy.isSensitive(url: tabURL, title: tabTitle) else { continue }
                guard Self.shouldExposeTabMetadata(title: tabTitle, url: tabURL, active: active, objective: objective) else { continue }
                if !active { nonActiveCount += 1; if nonActiveCount > maxNonActive { continue } }
                let idText = "tab-\(Int(id))"
                elements.append(UIElement(id: idText, role: "browser-tab", label: tabURL.isEmpty ? tabTitle : "\(tabTitle) · \(tabURL)", selected: active))
                if allowedOrigin != nil { lock.withLock { _ = authorizedFixtureTabIDs.insert(idText) } }
            }
            lock.withLock { documentToken = "tabs-only"; observationToken = generation }
            return Observation(app: browserName, window: "Browser tabs", elements: elements, browserObservationToken: generation)
        }
        if let tabID = lock.withLock({ self.tabID }), let number = Double(tabID) { payload["tabId"] = .number(number) }
        if includeTabs && !lock.withLock({ tabActivatedForTask }) { payload["includeTabs"] = .bool(true) }
        let result = try await broker.perform(taskID: taskID, method: "observe", payload: payload)
        guard case .object(let object) = result,
              case .string(let title)? = object["title"],
              case .string(let url)? = object["url"],
              case .string(let token)? = object["documentToken"],
              case .string(let generation)? = object["observationToken"],
              let rawTab = Self.tabString(object["tabId"]),
              case .array(let rawElements)? = object["elements"] else { throw BrowserEnvironmentError.malformed }
        if let allowedOrigin, URL(string: url)?.origin != allowedOrigin { throw BrowserEnvironmentError.outsideAcceptanceOrigin }
        guard generation.count <= 80, !generation.isEmpty else { throw BrowserEnvironmentError.malformed }
        guard (allowedOrigin == sensitiveFixtureOrigin && URL(string: url)?.origin == sensitiveFixtureOrigin)
            || !BrowserPrivacyPolicy.isSensitive(url: url, title: title) else {
            throw BrowserEnvironmentError.sensitivePage
        }
        lock.withLock { tabID = rawTab; documentToken = token; observationToken = generation; authorizedFixtureTabIDs.removeAll() }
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
        return Observation(app: browserName, window: String(title.prefix(240)), elements: elements,
                            browserObservationToken: generation)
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
        lock.withLock { tabID = newTab; documentToken = nil; observationToken = nil }
        lock.withLock { tabActivatedForTask = true }
        return true
    }

    public func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        guard let currentGeneration = lock.withLock({ observationToken }),
              obs.browserObservationToken == currentGeneration else { throw BrowserEnvironmentError.staleTarget }
        if step.action == "open_tab" {
            guard let url = Self.webURL(step.target) else { return false }
            if let allowedOrigin, url.origin != allowedOrigin { return false }
            let result = try await broker.perform(taskID: taskID, method: "openTab", payload: ["url": .string(url.absoluteString)])
            guard case .object(let resultObject) = result, case .bool(true)? = resultObject["confirmed"],
                  let newTab = Self.tabString(resultObject["tabId"]) else { return false }
            lock.withLock { tabID = newTab; documentToken = nil; observationToken = nil; tabActivatedForTask = true }
            return true
        }
        if step.action == "activate_tab" {
            guard let element, element.role == "browser-tab",
                  let observed = obs.elements.first(where: { $0.id == element.id }),
                  observed.role == element.role, observed.label == element.label,
                  let id = Double(element.id.dropFirst(4)) else { throw BrowserEnvironmentError.staleTarget }
            if allowedOrigin != nil, !lock.withLock({ authorizedFixtureTabIDs.contains(element.id) }) { return false }
            let reply = try await broker.perform(taskID: taskID, method: "activateTab", payload: ["tabId": .number(id)])
            guard case .object(let result) = reply, case .bool(true)? = result["confirmed"] else { return false }
            lock.withLock { tabID = String(Int(id)); documentToken = nil; observationToken = nil; tabActivatedForTask = true }
            return true
        }
        guard let currentTab = lock.withLock({ tabID }), let token = lock.withLock({ documentToken }) else {
            throw BrowserEnvironmentError.staleTarget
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
        if step.action == "key" {
            let rawKey = (step.text?.isEmpty == false ? step.text : step.target) ?? ""
            let mappedKey: String? = switch rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "return", "enter": "Enter"
            case "escape", "esc": "Escape"
            case "tab": "Tab"
            case "down", "arrowdown": "ArrowDown"
            case "up", "arrowup": "ArrowUp"
            default: nil
            }
            guard let mappedKey else { return false }
            var payload: [String: NativeBridgeJSON] = [
                "tabId": .number(Double(currentTab) ?? -1), "documentToken": .string(token),
                "observationToken": .string(currentGeneration),
                "action": .object(["action": .string("key"), "targetId": .string("__active__"),
                                   "targetRole": .string("document"), "targetLabel": .string(""),
                                   "value": .string(mappedKey)])
            ]
            if allowedOrigin == sensitiveFixtureOrigin { payload["sensitiveFixtureOrigin"] = .string(sensitiveFixtureOrigin) }
            let excludedDomains = Self.excludedDomainTokens
            if !excludedDomains.isEmpty { payload["excludedDomains"] = .array(excludedDomains.map(NativeBridgeJSON.string)) }
            let reply = try await broker.perform(taskID: taskID, method: "act", payload: payload)
            guard case .object(let result) = reply, case .bool(true)? = result["dispatched"] else { return false }
            return true
        }
        if step.action == "scroll" && element == nil {
            let delta = step.text == "up" ? "-500" : "500"
            var payload: [String: NativeBridgeJSON] = [
                "tabId": .number(Double(currentTab) ?? -1), "documentToken": .string(token),
                "observationToken": .string(currentGeneration),
                "action": .object(["action": .string("scroll"), "targetId": .string("__page__"),
                                   "targetRole": .string("document"), "targetLabel": .string(""),
                                   "value": .string(delta)])
            ]
            if allowedOrigin == sensitiveFixtureOrigin { payload["sensitiveFixtureOrigin"] = .string(sensitiveFixtureOrigin) }
            let excludedDomains = Self.excludedDomainTokens
            if !excludedDomains.isEmpty { payload["excludedDomains"] = .array(excludedDomains.map(NativeBridgeJSON.string)) }
            let reply = try await broker.perform(taskID: taskID, method: "act", payload: payload)
            guard case .object(let result) = reply, case .bool(true)? = result["dispatched"] else { return false }
            return true
        }
        guard let element,
              let observed = obs.elements.first(where: { $0.id == element.id }),
              observed.role == element.role, observed.label == element.label else { throw BrowserEnvironmentError.staleTarget }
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
            "observationToken": .string(currentGeneration),
            "action": .object(["action": .string(action), "targetId": .string(element.id),
                               "targetRole": .string(element.role), "targetLabel": .string(element.label)])
        ]
        if allowedOrigin == sensitiveFixtureOrigin { command["sensitiveFixtureOrigin"] = .string(sensitiveFixtureOrigin) }
        if let value { command["action"] = .object(["action": .string(action), "targetId": .string(element.id),
                                                     "targetRole": .string(element.role), "targetLabel": .string(element.label),
                                                     "value": .string(value)]) }
        if allowedOrigin == sensitiveFixtureOrigin { command["sensitiveFixtureOrigin"] = .string(sensitiveFixtureOrigin) }
        let excludedDomains = Self.excludedDomainTokens
        if !excludedDomains.isEmpty { command["excludedDomains"] = .array(excludedDomains.map(NativeBridgeJSON.string)) }
        let reply = try await broker.perform(taskID: taskID, method: "act", payload: command)
        guard case .object(let result) = reply, case .bool(true)? = result["dispatched"] else { return false }
        return true
    }

    private static func tabString(_ value: NativeBridgeJSON?) -> String? {
        switch value { case .number(let n): return n.isFinite && n >= 0 && n.rounded() == n ? String(Int(n)) : nil
        case .string(let s): return s
        default: return nil }
    }

    private static var excludedDomainTokens: [String] {
        Array(BrowserPrivacyPolicy.userExcludedDomains.map { String($0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
            .filter { $0.count > 1 }.prefix(64))
    }

    private static func webURL(_ raw: String) -> URL? {
        guard raw.utf8.count <= 2048, let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

public enum BrowserEnvironmentError: Error { case malformed, outsideAcceptanceOrigin, staleTarget, sensitivePage }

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

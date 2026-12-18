import Foundation

/// Browser Teach Once. Records ONLY inside an explicitly started demonstration, ONLY trusted user gestures on
/// authorized (non-private) tabs, as semantic targets (role + label + host), never coordinates, keystrokes or field
/// values. The result is a draft workflow; it must be approved before it runs. Replay re-resolves every target
/// against the live page by label/role, so layout changes don't break it, and each step is verified independently.
public struct BrowserWorkflow: Codable, Equatable, Identifiable, Sendable {
    public struct Step: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case open, click, fill, choose, submit, shortcut }
        public var kind: Kind
        public var host: String
        public var label: String      // semantic target (visible label), or URL for .open
        public var role: String
        public var parameter: String? // name of the input filled at run time (e.g. "query")
        /// Teach Once 2.0 (optional for backward-compatible decoding):
        public var optional: Bool?    // conditional step: skipped when its control isn't present (cookie banners, popups)
        public var newTab: Bool?      // .open in a new tab (multi-tab workflows)
        public var expectHost: String? // postcondition: host the browser should be on after this step
        public init(kind: Kind, host: String, label: String, role: String, parameter: String? = nil,
                    optional: Bool? = nil, newTab: Bool? = nil, expectHost: String? = nil) {
            self.kind = kind; self.host = host; self.label = label; self.role = role; self.parameter = parameter
            self.optional = optional; self.newTab = newTab; self.expectHost = expectHost
        }
    }
    public var id: String
    public var name: String
    public var objective: String
    public var steps: [Step]
    public var parameters: [String]
    public var approved: Bool
    public var expectedHost: String   // independent completion check: the run must end on this site
    public var created: Date
    public var runs: Int = 0
}

public final class BrowserTeachSession: @unchecked Sendable {
    public static let maxSteps = 40
    public static let maxDuration: TimeInterval = 15 * 60
    private let lock = NSLock()
    private var steps: [BrowserWorkflow.Step] = []
    private var started: Date?
    private var lastURL = ""
    private var lastTab = ""
    private var lastGestureAt = Date.distantPast
    private let clock: @Sendable () -> Date
    public init(clock: @escaping @Sendable () -> Date = Date.init) { self.clock = clock }

    public var isRecording: Bool {
        lock.withLock {
            guard let s = started else { return false }
            if clock().timeIntervalSince(s) > Self.maxDuration || steps.count >= Self.maxSteps { started = nil; return false }
            return true
        }
    }
    public func start() { lock.withLock { steps = []; lastURL = ""; lastTab = ""; lastGestureAt = .distantPast; started = clock() } }

    /// Page visited during the demo (authorized, non-private, non-sensitive pages only — caller filters private).
    public func visited(url: String, sensitive: Bool, tab: String = "") {
        guard isRecording, !sensitive, let u = URL(string: url), let h = u.host else { return }
        lock.withLock {
            let host = h.lowercased()
            // The first page is an explicit "open". Later navigation is recorded as an open only when it wasn't caused
            // by a recorded click/submit (typed address, bookmark, new tab) — multi-site workflows.
            let causedByGesture = clock().timeIntervalSince(lastGestureAt) < 4
            let newTab = !lastTab.isEmpty && !tab.isEmpty && tab != lastTab
            if (steps.isEmpty && lastURL.isEmpty) || newTab || (!causedByGesture && steps.last?.host != host) {
                let p = BrowserWorkflowV2.parameterize(url: url)
                var label = p.template
                if p.parameter == nil { var c = URLComponents(url: u, resolvingAgainstBaseURL: false); c?.query = nil; c?.fragment = nil; label = c?.url?.absoluteString ?? "https://\(h)" }
                if steps.count < Self.maxSteps {
                    steps.append(.init(kind: .open, host: host, label: label, role: "page", parameter: p.parameter, newTab: newTab ? true : nil, expectHost: host))
                }
            } else if causedByGesture, let i = steps.indices.last, steps[i].kind != .open, steps[i].expectHost == nil || steps[i].expectHost == steps[i].host {
                steps[i].expectHost = host   // postcondition learned from what actually happened
            }
            lastURL = url
            if !tab.isEmpty { lastTab = tab }
        }
    }

    public func gesture(_ a: BrowserContextStore.UserAction, host: String, sensitivePage: Bool) {
        guard isRecording, !sensitivePage else { return }
        let label = a.label.trimmingCharacters(in: .whitespacesAndNewlines)
        if BrowserWorkflowRules.isSecretLabel(label) || BrowserWorkflowRules.isSecretLabel(a.role) { return }
        let kind: BrowserWorkflow.Step.Kind
        var param: String?
        switch a.kind {
        case "click": kind = .click
        case "submit": kind = .submit
        case "key": kind = .shortcut
        case "change":
            if a.role.hasPrefix("input:text") || a.role.hasPrefix("input:search") || a.role == "textarea" || a.role.contains("textbox") || a.role.contains("searchbox") || a.role.contains("combobox") {
                kind = .fill; param = BrowserWorkflowRules.parameterName(label)
            } else { kind = .choose }
        default: return
        }
        guard kind == .shortcut || !label.isEmpty else { return }
        lock.withLock {
            lastGestureAt = clock(); if !a.tab.isEmpty { lastTab = a.tab }
            // Clicking into a field then changing it records only the fill.
            if kind == .fill, let last = steps.last, last.kind == .click, last.label == label { steps.removeLast() }
            if let last = steps.last, last.kind == kind, last.label == label, kind != .click { return }
            steps.append(.init(kind: kind, host: host.lowercased(), label: String(label.prefix(80)), role: a.role, parameter: param,
                               optional: BrowserWorkflowV2.isTransient(label) ? true : nil, expectHost: host.lowercased()))
        }
    }

    public func stop() -> [BrowserWorkflow.Step] { lock.withLock { started = nil; return steps } }

    public static func draft(name: String, objective: String, steps: [BrowserWorkflow.Step], now: Date = Date()) -> BrowserWorkflow? {
        let useful = steps.filter { $0.kind != .open }
        guard !useful.isEmpty else { return nil }
        var seen = Set<String>(), params: [String] = []
        var fixed = steps
        for i in fixed.indices where fixed[i].kind == .open {
            if let p = fixed[i].parameter { var q = p; var n = 2; while seen.contains(q) { q = "\(p)\(n)"; n += 1 }
                fixed[i].label = fixed[i].label.replacingOccurrences(of: "{\(p)}", with: "{\(q)}"); fixed[i].parameter = q; seen.insert(q); params.append(q) }
        }
        for i in fixed.indices where fixed[i].kind == .fill {
            var p = fixed[i].parameter ?? "input"
            var n = 2; let base = p
            while seen.contains(p) { p = "\(base)\(n)"; n += 1 }
            seen.insert(p); params.append(p); fixed[i].parameter = p
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return BrowserWorkflow(id: UUID().uuidString, name: clean.isEmpty ? "Browser workflow" : String(clean.prefix(60)),
                               objective: String(objective.prefix(200)), steps: fixed, parameters: params, approved: false,
                               expectedHost: fixed.last?.expectHost ?? fixed.last?.host ?? "", created: now)
    }
}

public enum BrowserWorkflowRules {
    static let secret = ["password", "passcode", "otp", "one-time", "card", "cvv", "cvc", "security code", "pin", "ssn", "token", "secret", "iban"]
    public static func isSecretLabel(_ s: String) -> Bool { let l = s.lowercased(); return secret.contains { l.contains($0) } }
    public static func parameterName(_ label: String) -> String {
        let w = label.lowercased().split { !$0.isLetter }.prefix(2).joined(separator: "_")
        return w.isEmpty ? "input" : w
    }
    /// Missing parameters for a run (empty when ready).
    public static func missing(_ w: BrowserWorkflow, values: [String: String]) -> [String] {
        w.parameters.filter { (values[$0] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }
    /// Re-grounds a learned target in the live page by label similarity and compatible role. Returns nil when ambiguous.
    public static func match(_ step: BrowserWorkflow.Step, candidates: [(id: String, label: String, role: String)]) -> String? {
        func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }.trimmingCharacters(in: .whitespaces) }
        let want = norm(step.label)
        guard !want.isEmpty else { return nil }
        let exact = candidates.filter { norm($0.label) == want }
        if exact.count == 1 { return exact[0].id }
        if exact.count > 1 { let r = exact.filter { $0.role == step.role }; return r.count == 1 ? r[0].id : nil }
        let wTokens = Set(want.split(separator: " "))
        let scored = candidates.map { c -> (String, Double) in
            let t = Set(norm(c.label).split(separator: " ")); guard !t.isEmpty else { return (c.id, 0) }
            return (c.id, Double(t.intersection(wTokens).count) / Double(t.union(wTokens).count) + (c.role == step.role ? 0.1 : 0))
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= 0.5 else { return nil }
        if scored.count > 1, scored[1].1 >= best.1 - 0.05 { return nil }   // ambiguous: refuse rather than guess
        return best.0
    }
}

/// Persistent, user-editable list of browser workflows (JSON file in the app profile).
public final class BrowserWorkflowStore: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    public private(set) var items: [BrowserWorkflow] = []
    public init(directory: URL) {
        url = directory.appendingPathComponent("browser-workflows.json")
        if let d = try? Data(contentsOf: url) { items = (try? JSONDecoder().decode([BrowserWorkflow].self, from: d)) ?? [] }
    }
    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
    }
    public func all() -> [BrowserWorkflow] { lock.withLock { items } }
    public func upsert(_ w: BrowserWorkflow) { lock.withLock { items.removeAll { $0.id == w.id }; items.append(w); save() } }
    public func delete(_ id: String) { lock.withLock { items.removeAll { $0.id == id }; save() } }
    public func setApproved(_ id: String, _ on: Bool) { lock.withLock { if let i = items.firstIndex(where: { $0.id == id }) { items[i].approved = on; save() } } }
    public func rename(_ id: String, _ name: String) { lock.withLock { if let i = items.firstIndex(where: { $0.id == id }) { items[i].name = String(name.prefix(60)); save() } } }
    /// Edit a step (user review): toggle optional, change the label to re-target, or remove it.
    public func editStep(_ id: String, index: Int, label: String? = nil, optional: Bool? = nil, remove: Bool = false) {
        lock.withLock {
            guard let i = items.firstIndex(where: { $0.id == id }), items[i].steps.indices.contains(index) else { return }
            if remove { items[i].steps.remove(at: index) } else {
                if let l = label?.trimmingCharacters(in: .whitespaces), !l.isEmpty { items[i].steps[index].label = String(l.prefix(200)) }
                if let o = optional { items[i].steps[index].optional = o }
            }
            items[i].approved = false   // edits require re-approval
            save()
        }
    }
    public func noteRun(_ id: String) { lock.withLock { if let i = items.firstIndex(where: { $0.id == id }) { items[i].runs += 1; save() } } }
    public func find(_ name: String) -> BrowserWorkflow? {
        let n = name.lowercased()
        return lock.withLock { items.first { $0.id == name } ?? items.first { $0.name.lowercased() == n } ?? items.first { $0.name.lowercased().contains(n) && !n.isEmpty } }
    }
}

/// Browser Time Machine: natural retrieval over local history + saved workspaces. Purely local; nothing sent anywhere.
public enum BrowserTimeMachine {
    public struct Hit: Equatable, Sendable { public let url: String; public let title: String; public let date: Date; public let score: Double }
    /// Ranks entries by query-term overlap with title/URL, with recency decay and an optional time window parsed
    /// from words like "yesterday", "last week", "today".
    public static func recall(_ query: String, entries: [(url: String, title: String, date: Date)], now: Date = Date(), limit: Int = 8) -> [Hit] {
        let q = query.lowercased()
        let cal = Calendar.current
        var from = Date.distantPast, to = Date.distantFuture
        if q.contains("today") { from = cal.startOfDay(for: now) }
        else if q.contains("yesterday") { to = cal.startOfDay(for: now); from = to.addingTimeInterval(-86400) }
        else if q.contains("last week") || q.contains("this week") { from = now.addingTimeInterval(-7 * 86400) }
        else if q.contains("last month") { from = now.addingTimeInterval(-31 * 86400) }
        let stop: Set<String> = ["the", "a", "an", "i", "was", "that", "page", "site", "about", "on", "of", "what", "which", "find", "show", "me", "visited", "looking", "at", "yesterday", "today", "last", "week", "month", "this", "earlier", "from", "my", "where", "read"]
        let terms = q.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 && !stop.contains($0) }
        var best: [String: Hit] = [:]
        for e in entries where e.date >= from && e.date < to {
            let hay = (e.title + " " + e.url).lowercased()
            let m = terms.isEmpty ? 1 : terms.filter { hay.contains($0) }.count
            guard m > 0 else { continue }
            let age = max(0, now.timeIntervalSince(e.date)) / 86400
            let s = Double(m) / Double(max(terms.count, 1)) + 0.3 / (1 + age)
            if (best[e.url]?.score ?? -1) < s { best[e.url] = Hit(url: e.url, title: e.title, date: e.date, score: s) }
        }
        return best.values.sorted { $0.score != $1.score ? $0.score > $1.score : $0.date > $1.date }.prefix(limit).map { $0 }
    }
    /// Retention: drops entries older than `days` (0 = keep forever).
    public static func retained<T>(_ items: [T], days: Int, date: (T) -> Date, now: Date = Date()) -> [T] {
        guard days > 0 else { return items }
        let cut = now.addingTimeInterval(-Double(days) * 86400)
        return items.filter { date($0) >= cut }
    }
}

/// Media transcript helpers: parses WebVTT/caption cues into timestamped text and finds sections by topic.
public enum BrowserTranscript {
    public struct Cue: Equatable, Sendable { public let start: Double; public let text: String
        public init(start: Double, text: String) { self.start = start; self.text = text } }
    public static func parseVTT(_ s: String) -> [Cue] {
        var out: [Cue] = []
        let blocks = s.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n")
        for b in blocks {
            let lines = b.split(separator: "\n").map(String.init)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let start = seconds(String(lines[i].components(separatedBy: "-->")[0]))
            let text = lines[(i + 1)...].joined(separator: " ").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            if let start, !text.isEmpty, out.last?.text != text { out.append(Cue(start: start, text: text)) }
        }
        return out
    }
    public static func seconds(_ s: String) -> Double? {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: " ")[0].replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        guard !p.isEmpty, p.count <= 3 else { return nil }
        return p.reduce(0) { $0 * 60 + $1 }
    }
    public static func stamp(_ t: Double) -> String { let s = Int(t); return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60) }
    /// Compact "[m:ss] text" lines, bounded for model context.
    public static func compact(_ cues: [Cue], maxChars: Int = 6000) -> String {
        var out = "", lastStamp = -100.0
        for c in cues {
            let line = (c.start - lastStamp >= 30 ? "\n[\(stamp(c.start))] " : " ") + c.text
            if c.start - lastStamp >= 30 { lastStamp = c.start }
            if out.count + line.count > maxChars { break }
            out += line
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// First cue matching the topic words (for "jump to where they explain X").
    public static func find(_ topic: String, in cues: [Cue]) -> Cue? {
        let terms = topic.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 2 }
        guard !terms.isEmpty else { return nil }
        var best: Cue?, bestN = 0
        for c in cues {
            let l = c.text.lowercased()
            let n = terms.filter { l.contains($0) }.count
            if n > bestN { best = c; bestN = n }   // earliest cue wins ties
        }
        return best
    }
}

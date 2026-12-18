import Foundation

// MARK: - Teach Once 2.0 helpers (multi-tab/site, parameterized URLs, optional steps, step postconditions)

public enum BrowserWorkflowV2 {
    /// Labels of transient UI that may or may not appear on a later run (cookie banners, popups). Steps on these are
    /// conditional: skipped when the control isn't present instead of blocking the run.
    static let transient = ["accept", "accept all", "agree", "got it", "dismiss", "close", "no thanks", "not now", "allow", "reject all", "continue without", "maybe later", "ok"]
    public static func isTransient(_ label: String) -> Bool {
        let l = label.lowercased().trimmingCharacters(in: .whitespaces)
        return transient.contains { l == $0 || (l.hasPrefix($0 + " ") && l.count < 30) } || l.contains("cookie")
    }

    /// Replaces `{name}` placeholders in an open-step URL with percent-encoded run values. Returns nil when a placeholder
    /// is unfilled or the result isn't an http(s) URL (no javascript:/file: injection through parameters).
    public static func substitute(_ template: String, values: [String: String]) -> String? {
        var out = template
        let names = placeholders(template)
        for n in names {
            guard let v = values[n]?.trimmingCharacters(in: .whitespaces), !v.isEmpty,
                  let enc = v.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+#?/"))) else { return nil }
            out = out.replacingOccurrences(of: "{\(n)}", with: enc)
        }
        guard let u = URL(string: out), ["http", "https"].contains(u.scheme?.lowercased() ?? ""), u.host != nil else { return nil }
        return out
    }
    public static func placeholders(_ s: String) -> [String] {
        var out: [String] = []
        var rest = Substring(s)
        while let a = rest.firstIndex(of: "{"), let b = rest[a...].firstIndex(of: "}") {
            let n = String(rest[rest.index(after: a)..<b])
            if !n.isEmpty, n.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }), !out.contains(n) { out.append(n) }
            rest = rest[rest.index(after: b)...]
        }
        return out
    }
    /// Turns a recorded start URL into a template: the value of a search-like query parameter becomes `{name}`.
    public static func parameterize(url: String, name: String = "query") -> (template: String, parameter: String?) {
        guard var c = URLComponents(string: url), let items = c.queryItems, !items.isEmpty else { return (url, nil) }
        let keys = ["q", "query", "search", "s", "k", "keyword", "keywords", "term", "search_query", "text"]
        guard let i = items.firstIndex(where: { keys.contains($0.name.lowercased()) && !($0.value ?? "").isEmpty }) else { return (url, nil) }
        // Only the search parameter is kept (as a placeholder, never its value); other parameters may carry
        // session ids or personal data and are dropped.
        c.queryItems = [URLQueryItem(name: items[i].name, value: "__PARAM__")]; c.fragment = nil
        guard let s = c.url?.absoluteString else { return (url, nil) }
        return (s.replacingOccurrences(of: "__PARAM__", with: "{\(name)}"), name)
    }
    /// Postcondition check after a step: the browser must be on the step's expected host (when recorded).
    public static func hostMatches(_ host: String, expected: String?) -> Bool {
        guard let e = expected?.lowercased(), !e.isEmpty else { return true }
        let h = host.lowercased()
        return h == e || h.hasSuffix("." + e) || e.hasSuffix("." + h)
    }
}

// MARK: - Dream Mode: persistent background research + scheduled workflows (while the app runs)

public struct DreamJob: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case research, workflow }
    public var id: String
    public var kind: Kind
    public var objective: String          // research question, or workflow name
    public var inputs: [String: String]
    public var intervalHours: Double      // 0 = run once
    public var nextRun: Date
    public var enabled: Bool
    public var lastRun: Date?
    public var lastStatus: String?        // done | unverified | failed | cancelled
    public var lastDeliverable: String?   // file name of the verified report (never contents here)
    public var failures: Int
    public init(kind: Kind, objective: String, inputs: [String: String] = [:], intervalHours: Double, start: Date) {
        id = UUID().uuidString; self.kind = kind; self.objective = String(objective.prefix(300)); self.inputs = inputs
        self.intervalHours = max(0, min(intervalHours, 24 * 30)); nextRun = start; enabled = true; failures = 0
    }
}

public final class DreamScheduler: @unchecked Sendable {
    public static let maxJobs = 20
    private let url: URL?
    private let lock = NSLock()
    private var jobs: [DreamJob] = []
    private var running = Set<String>()
    public init(directory: URL?) {
        url = directory?.appendingPathComponent("dream-jobs.json")
        if let url, let d = try? Data(contentsOf: url) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            jobs = (try? dec.decode([DreamJob].self, from: d)) ?? []
        }
    }
    private func save() {
        guard let url else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(jobs) { try? d.write(to: url, options: [.atomic, .completeFileProtection]) }
    }
    public func all() -> [DreamJob] { lock.withLock { jobs } }
    @discardableResult public func add(_ j: DreamJob) -> Bool {
        lock.withLock { guard jobs.count < Self.maxJobs else { return false }; jobs.append(j); save(); return true }
    }
    public func remove(_ id: String) { lock.withLock { jobs.removeAll { $0.id == id }; running.remove(id); save() } }
    public func setEnabled(_ id: String, _ on: Bool) { lock.withLock { if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].enabled = on; save() } } }
    public func find(_ q: String) -> DreamJob? {
        let n = q.lowercased()
        return lock.withLock { jobs.first { $0.id == q } ?? jobs.first { !n.isEmpty && $0.objective.lowercased().contains(n) } }
    }
    /// Jobs due now that may start, given resource headroom. At most `slots` jobs; never one that's already running.
    /// Jobs that failed 3 times in a row are disabled (no uncontrolled retry loop).
    public func claimDue(now: Date, slots: Int, resourcesOK: Bool) -> [DreamJob] {
        guard resourcesOK, slots > 0 else { return [] }
        return lock.withLock {
            let due = jobs.filter { $0.enabled && $0.nextRun <= now && !running.contains($0.id) }.sorted { $0.nextRun < $1.nextRun }.prefix(slots)
            for j in due { running.insert(j.id) }
            return Array(due)
        }
    }
    /// Records an outcome. Only `done` with a deliverable counts as success; others back off exponentially.
    public func finish(_ id: String, status: String, deliverable: String?, now: Date) {
        lock.withLock {
            running.remove(id)
            guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
            jobs[i].lastRun = now; jobs[i].lastStatus = status
            let ok = status == "done" && deliverable != nil
            if ok { jobs[i].lastDeliverable = deliverable; jobs[i].failures = 0 } else if status != "cancelled" { jobs[i].failures += 1 }
            if jobs[i].failures >= 3 { jobs[i].enabled = false }
            if jobs[i].intervalHours == 0 && (ok || status == "cancelled") { jobs[i].enabled = false }
            let base = jobs[i].intervalHours > 0 ? jobs[i].intervalHours * 3600 : 1800
            jobs[i].nextRun = now.addingTimeInterval(ok ? base : min(base, 1800) * pow(2, Double(max(jobs[i].failures - 1, 0))))
            save()
        }
    }
    public func isRunning(_ id: String) -> Bool { lock.withLock { running.contains(id) } }
    /// Parses "every day", "hourly", "every 6 hours", "weekly", "once" into hours.
    public static func interval(_ s: String) -> Double {
        let l = s.lowercased()
        if l.contains("hour") { let n = Double(l.split { !$0.isNumber }.first.map(String.init) ?? "") ?? 1; return max(1, n) }
        if l.contains("week") { return 168 }
        if l.contains("day") || l.contains("daily") || l.contains("morning") || l.contains("night") { return 24 }
        return 0
    }
}

// MARK: - Proactive browser intelligence (evidence-based, rate-limited, configurable)

public enum ProactiveLevel: String, Codable, CaseIterable, Sendable { case off, quiet, normal }

public struct BrowserSignals: Sendable {
    public var jsErrors = 0
    public var failedDownloads: [String] = []
    public var tabTitles: [String] = []
    public var hostVisitCounts: [String: Int] = [:]   // visits per host in the last day
    public var hasTranscript = false
    public var unfinishedTasks: [String] = []
    public var dialogOpen = false
    public init() {}
}

public struct BrowserSuggestion: Equatable, Sendable, Identifiable {
    public let id: String       // stable key used for rate-limiting/dismissal
    public let text: String
    public let action: String   // browser_control action that fulfils it
    public let priority: Int
}

public final class BrowserProactive: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [String: Date] = [:]
    private var dismissed = Set<String>()
    public var cooldown: TimeInterval = 30 * 60
    public init() {}

    public static func candidates(_ s: BrowserSignals) -> [BrowserSuggestion] {
        var out: [BrowserSuggestion] = []
        if let f = s.failedDownloads.first { out.append(.init(id: "dl:\(f)", text: "The download “\(f.prefix(60))” failed. Retry it?", action: "downloads", priority: 3)) }
        if s.jsErrors >= 3 { out.append(.init(id: "js", text: "This page is reporting \(s.jsErrors) script errors. Want me to diagnose them?", action: "console", priority: 1)) }
        if let t = s.unfinishedTasks.first { out.append(.init(id: "task:\(t.prefix(40))", text: "You have an unfinished browser task: “\(t.prefix(60))”. Continue it?", action: "recall", priority: 2)) }
        if s.tabTitles.count >= 4, let topic = sharedTopic(s.tabTitles) {
            out.append(.init(id: "tabs:\(topic)", text: "\(s.tabTitles.count) tabs look related to “\(topic)”. Summarize or compare them?", action: "summarize_tabs", priority: 1))
        }
        if let (h, n) = s.hostVisitCounts.max(by: { $0.value < $1.value }), n >= 5 {
            out.append(.init(id: "repeat:\(h)", text: "You've done similar steps on \(h) \(n) times today. Teach me once and I can repeat it?", action: "teach_start", priority: 0))
        }
        if s.hasTranscript { out.append(.init(id: "video", text: "This video has a transcript. Ask me what it covers or to jump to a topic.", action: "transcript", priority: 0)) }
        return out.sorted { $0.priority > $1.priority }
    }
    /// Most frequent meaningful word shared by at least half of the titles.
    static func sharedTopic(_ titles: [String]) -> String? {
        let stop: Set<String> = ["the", "and", "for", "with", "you", "your", "how", "what", "best", "new", "from", "home", "page", "youtube", "google", "search", "amazon", "wikipedia"]
        var count: [String: Int] = [:]
        for t in titles { for w in Set(t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) where w.count > 3 && !stop.contains(w) { count[w, default: 0] += 1 } }
        guard let best = count.max(by: { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }), best.value * 2 >= titles.count else { return nil }
        return best.key
    }
    /// Suggestions that may be shown now: none when off, only high-priority when quiet, never while a dialog needs the
    /// user, each at most once per cooldown, never after dismissal, at most `limit`.
    public func next(_ s: BrowserSignals, level: ProactiveLevel, now: Date = Date(), limit: Int = 1) -> [BrowserSuggestion] {
        guard level != .off, !s.dialogOpen else { return [] }
        let minPriority = level == .quiet ? 2 : 0
        return lock.withLock {
            let pick = Self.candidates(s).filter { $0.priority >= minPriority && !dismissed.contains($0.id) && now.timeIntervalSince(shown[$0.id] ?? .distantPast) >= cooldown }.prefix(limit)
            for p in pick { shown[p.id] = now }
            return Array(pick)
        }
    }
    public func dismiss(_ id: String) { lock.withLock { _ = dismissed.insert(id) } }
}

// MARK: - Context budgeting (token economy)

public enum BrowserContextBudget {
    /// Picks how many page characters to include for a model call given the number of pages, a total budget and
    /// thermal/low-power state, so multi-tab requests don't blow up token usage.
    public static func perPage(pages: Int, total: Int = 12_000, constrained: Bool) -> Int {
        let budget = constrained ? total / 2 : total
        return max(400, min(4000, budget / max(pages, 1)))
    }
}

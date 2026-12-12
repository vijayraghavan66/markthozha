import Foundation

/// Spec F-ROUTINE. Explicitly authorised, inspectable routines. A routine only
/// *notifies* or *proposes*; it never performs a consequential action on its
/// own. No screen capture, no hidden monitoring: every monitor is listed here.
public struct Routine: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case lowDisk          // free space on the home volume below threshold (GB)
        case taskFinished     // a background task reached a terminal state
        case unfinishedReminder // tasks interrupted/unverified older than N hours
        case scheduledMessage // at a time each day, post a reminder text
        case appCrashed       // new crash report for a watched app name
    }
    public var id: String
    public var kind: Kind
    public var name: String
    public var enabled: Bool
    public var threshold: Double       // GB, hours, or HH*60+MM for scheduled
    public var text: String            // reminder text / watched app name
    public var lastFired: Date?
    public var minInterval: TimeInterval // rate limit between firings
}

public struct RoutineFiring: Codable, Equatable, Sendable {
    public var routineID: String; public var at: Date; public var message: String
}

/// Read-only system facts a routine may inspect. Injected for testability.
public protocol RoutineSensors: Sendable {
    func freeDiskGB() -> Double?
    func crashReports(since: Date, appName: String) -> Int
}

public struct SystemSensors: RoutineSensors {
    public init() {}
    public func freeDiskGB() -> Double? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let b = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return Double(b) / 1_000_000_000
    }
    public func crashReports(since: Date, appName: String) -> Int {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/DiagnosticReports")
        guard !appName.isEmpty, let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey]) else { return 0 }
        return items.filter { u in
            u.lastPathComponent.hasPrefix(appName) &&
            ((try? u.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) > since
        }.count
    }
}

public final class RoutineStore: @unchecked Sendable {
    public struct Doc: Codable { public var routines: [Routine] = []; public var history: [RoutineFiring] = []
        public var quietStart: Int? = nil; public var quietEnd: Int? = nil; public var paused = false
        public init() {} }
    private let store: JSONStore<Doc>; private var doc: Doc; private let lock = NSLock()
    public init(paths: AppPaths) { store = JSONStore(url: paths.file("routines.json")); doc = store.load(default: Doc()) }
    private func mutate<T>(_ b: (inout Doc) -> T) -> T { lock.lock(); defer { lock.unlock() }; let r = b(&doc); try? store.save(doc); return r }
    public var snapshot: Doc { lock.lock(); defer { lock.unlock() }; return doc }

    @discardableResult
    public func add(_ kind: Routine.Kind, name: String, threshold: Double, text: String = "", minInterval: TimeInterval = 3600) -> Routine {
        let r = Routine(id: newID("rtn"), kind: kind, name: name, enabled: true, threshold: threshold, text: text, lastFired: nil, minInterval: minInterval)
        mutate { $0.routines.append(r) }; return r
    }
    public func setEnabled(_ id: String, _ on: Bool) { mutate { d in if let i = d.routines.firstIndex(where: { $0.id == id }) { d.routines[i].enabled = on } } }
    public func remove(_ id: String) { mutate { $0.routines.removeAll { $0.id == id } } }
    public func setPaused(_ p: Bool) { mutate { $0.paused = p } }
    /// Quiet hours as minutes-of-day; nil disables. Wraps midnight.
    public func setQuietHours(start: Int?, end: Int?) { mutate { $0.quietStart = start; $0.quietEnd = end } }

    public static func minuteOfDay(_ text: String) -> Int? {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    public static func inQuiet(_ minute: Int, start: Int?, end: Int?) -> Bool {
        guard let s = start, let e = end, s != e else { return false }
        return s < e ? (minute >= s && minute < e) : (minute >= s || minute < e)
    }

    /// Evaluates all routines once. Returns notifications to show; records history.
    public func evaluate(now: Date = Date(), tasks: [TaskRecord], sensors: RoutineSensors, calendar: Calendar = .current) -> [RoutineFiring] {
        let d = snapshot
        guard !d.paused else { return [] }
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let quiet = Self.inQuiet(minute, start: d.quietStart, end: d.quietEnd)
        var out: [RoutineFiring] = []
        for r in d.routines where r.enabled {
            if let l = r.lastFired, now.timeIntervalSince(l) < r.minInterval { continue }
            var msg: String?
            switch r.kind {
            case .lowDisk:
                if let g = sensors.freeDiskGB(), g < r.threshold { msg = String(format: "Low disk space: %.1f GB free", g) }
            case .taskFinished:
                let since = r.lastFired ?? now.addingTimeInterval(-r.minInterval)
                let fin = tasks.filter { $0.parentID == nil && $0.state.isTerminal && $0.updated > since }
                if !fin.isEmpty { msg = "\(fin.count) background task(s) finished" }
            case .unfinishedReminder:
                let old = tasks.filter { ($0.state == .interrupted || $0.state == .unverified || $0.state == .paused)
                    && now.timeIntervalSince($0.updated) > r.threshold * 3600 }
                if !old.isEmpty { msg = "\(old.count) unfinished objective(s) need your review" }
            case .scheduledMessage:
                guard r.threshold.isFinite, (0..<1440).contains(r.threshold), !r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let at = Int(r.threshold)
                let firedToday = r.lastFired.map { calendar.isDate($0, inSameDayAs: now) } ?? false
                if minute >= at && minute < at + 30 && !firedToday { msg = r.text }
            case .appCrashed:
                let since = r.lastFired ?? now.addingTimeInterval(-r.minInterval)
                let n = sensors.crashReports(since: since, appName: r.text)
                if n > 0 { msg = "\(r.text) crashed (\(n) new report\(n == 1 ? "" : "s"))" }
            }
            guard let m = msg else { continue }
            // Quiet hours suppress the notification and don't consume the firing.
            if quiet && r.kind != .scheduledMessage { continue }
            if quiet { continue }
            out.append(RoutineFiring(routineID: r.id, at: now, message: m))
        }
        if !out.isEmpty {
            mutate { d in
                for f in out { if let i = d.routines.firstIndex(where: { $0.id == f.routineID }) { d.routines[i].lastFired = now } }
                d.history.append(contentsOf: out); if d.history.count > 500 { d.history.removeFirst(d.history.count - 500) }
            }
        }
        return out
    }
}

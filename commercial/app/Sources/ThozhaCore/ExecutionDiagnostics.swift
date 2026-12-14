import Foundation

public enum ExecutionTraceLevel: String, Codable, CaseIterable, Sendable {
    case off, basic, detailed
}

/// Structured local trace for one task. User text is absent unless the user
/// explicitly enabled content capture before the task began.
public struct ExecutionTraceRecord: Codable, Equatable, Sendable, Identifiable {
    public struct Event: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var at: Date
        public var stage: String
        public var durationMs: Int?
        public var outcome: String
        public var failureCategory: String?
        public var action: String?
        public var targetRole: String?
        public var retryCount: Int?
        public var providerLatencyMs: Int?
        public var expectedPostconditionKind: String?
        public var observedPostcondition: String?
        public var targetWindow: String?
        public var detail: String?

        public init(id: String = UUID().uuidString, at: Date = Date(), stage: String,
                    durationMs: Int? = nil, outcome: String, failureCategory: String? = nil,
                    action: String? = nil, targetRole: String? = nil, retryCount: Int? = nil,
                    providerLatencyMs: Int? = nil, expectedPostconditionKind: String? = nil,
                    observedPostcondition: String? = nil, targetWindow: String? = nil, detail: String? = nil) {
            self.id = id; self.at = at; self.stage = String(stage.prefix(48))
            self.durationMs = durationMs.map { max(0, min($0, 3_600_000)) }
            self.outcome = String(outcome.prefix(40))
            self.failureCategory = failureCategory.map { String($0.prefix(64)) }
            self.action = action.map { String($0.prefix(32)) }
            self.targetRole = targetRole.map { String($0.prefix(32)) }
            self.retryCount = retryCount.map { max(0, min($0, 100)) }
            self.providerLatencyMs = providerLatencyMs.map { max(0, min($0, 3_600_000)) }
            self.expectedPostconditionKind = expectedPostconditionKind.map { String($0.prefix(32)) }
            self.observedPostcondition = observedPostcondition.map { String($0.prefix(32)) }
            self.targetWindow = targetWindow.map { String($0.prefix(160)) }
            self.detail = detail.map { String(Redactor.redact($0).prefix(240)) }
        }
    }

    public var id: String                 // same opaque ID as the durable task
    public var conversationID: String
    public var startedAt: Date
    public var updatedAt: Date
    public var capability: String
    public var provider: String?
    public var model: String?
    public var targetApplication: String?
    public var targetBundleID: String?
    public var targetWindow: String?
    public var instructionLength: Int
    public var capturedInstruction: String?
    public var capturesContent: Bool
    public var level: ExecutionTraceLevel
    public var outcome: String?
    public var failureCategory: String?
    public var durationMs: Int?
    public var events: [Event]

    public init(id: String, conversationID: String, startedAt: Date = Date(), capability: String,
                provider: String? = nil, model: String? = nil, targetApplication: String? = nil,
                targetBundleID: String? = nil, instruction: String, level: ExecutionTraceLevel,
                captureInstruction: Bool = false) {
        self.id = String(id.prefix(96)); self.conversationID = String(conversationID.prefix(96))
        self.startedAt = startedAt; updatedAt = startedAt
        self.capability = String(capability.prefix(48)); self.provider = provider.map { String($0.prefix(64)) }
        self.model = model.map { String($0.prefix(96)) }
        self.targetApplication = targetApplication.map { String($0.prefix(96)) }
        self.targetBundleID = targetBundleID.map { String($0.prefix(160)) }; targetWindow = nil
        instructionLength = instruction.utf8.count
        capturedInstruction = captureInstruction ? String(Redactor.redact(instruction).prefix(2000)) : nil
        capturesContent = captureInstruction
        self.level = level; events = []
    }

    public struct Sanitized: Codable, Equatable, Sendable {
        public struct Event: Codable, Equatable, Sendable {
            public var at: Date
            public var stage: String
            public var durationMs: Int?
            public var outcome: String
            public var failureCategory: String?
            public var action: String?
            public var targetRole: String?
            public var retryCount: Int?
            public var providerLatencyMs: Int?
            public var expectedPostconditionKind: String?
            public var observedPostcondition: String?
        }
        public var traceID: String
        public var startedAt: Date
        public var capability: String
        public var provider: String?
        public var model: String?
        public var outcome: String?
        public var failureCategory: String?
        public var durationMs: Int?
        public var events: [Event]
    }

    public var sanitized: Sanitized {
        .init(traceID: id, startedAt: startedAt, capability: capability, provider: provider, model: model,
              outcome: outcome, failureCategory: failureCategory, durationMs: durationMs,
              events: events.map { .init(at: $0.at, stage: $0.stage, durationMs: $0.durationMs,
                                          outcome: $0.outcome, failureCategory: $0.failureCategory,
                                          action: $0.action, targetRole: $0.targetRole,
                                          retryCount: $0.retryCount, providerLatencyMs: $0.providerLatencyMs,
                                          expectedPostconditionKind: $0.expectedPostconditionKind,
                                          observedPostcondition: $0.observedPostcondition) })
    }
}

/// Owner-only, bounded trace history. It records stage metadata by default and
/// stores the original objective only after explicit diagnostic opt-in.
public final class ExecutionTraceStore: @unchecked Sendable {
    private let store: JSONStore<[ExecutionTraceRecord]>
    private var records: [ExecutionTraceRecord]
    private var ids: Set<String>
    private let lock = NSLock()
    private let persistenceQueue = DispatchQueue(label: "com.thozha.execution-traces.persistence", qos: .utility)
    private var saveScheduled = false
    private let maxRecords: Int
    private let maxEventsPerRecord: Int

    public init(paths: AppPaths, maxRecords: Int = 128, maxEventsPerRecord: Int = 64) {
        store = JSONStore(url: paths.file("execution-traces.json"))
        records = store.load(default: [])
        ids = Set(records.map(\.id))
        self.maxRecords = max(1, maxRecords); self.maxEventsPerRecord = max(1, maxEventsPerRecord)
        trimAndSave()
    }

    public var all: [ExecutionTraceRecord] { lock.lock(); defer { lock.unlock() }; return records }
    public var persistenceFailure: String? { store.lastFailure }
    public func contains(_ traceID: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(traceID) }

    public func begin(_ record: ExecutionTraceRecord) {
        guard record.level != .off else { return }
        lock.lock()
        records.removeAll { $0.id == record.id }
        records.append(record); ids.insert(record.id); trimLocked()
        let snapshot = records
        persistAsynchronously(snapshot)
        lock.unlock()
    }

    public func append(_ event: ExecutionTraceRecord.Event, to traceID: String) {
        lock.lock()
        guard let i = records.firstIndex(where: { $0.id == traceID }), records[i].level != .off else { lock.unlock(); return }
        var stored = event
        if records[i].level == .basic {
            stored.action = nil; stored.targetRole = nil; stored.retryCount = nil; stored.providerLatencyMs = nil
        }
        if !records[i].capturesContent { stored.detail = nil }
        if !records[i].capturesContent { stored.targetWindow = nil }
        records[i].events.append(stored); records[i].updatedAt = event.at
        if records[i].events.count > maxEventsPerRecord {
            records[i].events.removeFirst(records[i].events.count - maxEventsPerRecord)
        }
        let schedule = !saveScheduled
        saveScheduled = true
        lock.unlock()
        if schedule {
            persistenceQueue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in self?.flushScheduled() }
        }
    }

    public func updateContext(_ traceID: String, provider: String? = nil, model: String? = nil,
                              targetApplication: String? = nil, targetBundleID: String? = nil,
                              targetWindow: String? = nil) {
        lock.lock()
        guard let i = records.firstIndex(where: { $0.id == traceID }) else { lock.unlock(); return }
        if let provider { records[i].provider = String(provider.prefix(64)) }
        if let model { records[i].model = String(model.prefix(96)) }
        if let targetApplication { records[i].targetApplication = String(targetApplication.prefix(96)) }
        if let targetBundleID { records[i].targetBundleID = String(targetBundleID.prefix(160)) }
        if records[i].capturesContent, let targetWindow { records[i].targetWindow = String(Redactor.redact(targetWindow).prefix(160)) }
        records[i].updatedAt = Date(); let snapshot = records
        persistAsynchronously(snapshot); lock.unlock()
    }

    public func finish(_ traceID: String, outcome: String, failureCategory: String? = nil, at: Date = Date()) {
        lock.lock()
        guard let i = records.firstIndex(where: { $0.id == traceID }) else { lock.unlock(); return }
        guard records[i].outcome == nil else { lock.unlock(); return }
        records[i].updatedAt = at
        records[i].outcome = String(outcome.prefix(40))
        records[i].failureCategory = failureCategory.map { String($0.prefix(64)) }
        records[i].durationMs = max(0, Int(at.timeIntervalSince(records[i].startedAt) * 1000))
        trimLocked(); let snapshot = records; persistAsynchronously(snapshot); lock.unlock()
    }

    public func removeAll() {
        lock.lock(); records.removeAll(); ids.removeAll(); let snapshot = records; saveScheduled = false
        persistAsynchronously(snapshot); lock.unlock()
    }

    /// Export deliberately omits conversation IDs, app/bundle/window names,
    /// objectives, targets, event details, and any page content.
    public func sanitizedExport() -> Data {
        let snapshot = all.map(\.sanitized)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(snapshot)) ?? Data("[]".utf8)
    }

    private func trimAndSave() {
        lock.lock(); trimLocked(); let snapshot = records; persistAsynchronously(snapshot); lock.unlock()
    }

    private func flushScheduled() {
        lock.lock(); saveScheduled = false; let snapshot = records; lock.unlock()
        try? store.save(snapshot)
    }

    /// Enqueue while the record lock is held so snapshots reach the serial writer
    /// in mutation order without making the caller wait for disk I/O.
    private func persistAsynchronously(_ snapshot: [ExecutionTraceRecord]) {
        persistenceQueue.async { [store] in try? store.save(snapshot) }
    }

    private func trimLocked() {
        if records.count > maxRecords { records.removeFirst(records.count - maxRecords) }
        ids = Set(records.map(\.id))
    }
}

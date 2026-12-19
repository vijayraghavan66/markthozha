import Foundation

/// Off-main-thread browser context ingestion and reference resolution.
///
/// The page observer posts messages on the main thread (WKScriptMessageHandler). Parsing,
/// element extraction, change recording and semantic matching are moved here onto one
/// serial utility queue so the UI thread only pays for an enqueue.
///
/// Guarantees:
/// - **Ordering**: messages for every tab are applied in arrival order (single serial queue).
/// - **Versioning**: each message carries the document version captured on the main thread at
///   receipt; the store drops it atomically if the tab navigated since (stale-result rejection).
/// - **Coalescing**: a newer snapshot for the same frame supersedes queued older snapshots.
/// - **Backpressure**: per-tab pending work is bounded; on overflow the backlog is discarded and
///   one fresh page rescan is requested instead of growing memory or latency.
/// - **No authorization change**: the store applies the same private/authorized/rate-limit checks.
public final class ContextPipeline: @unchecked Sendable {
    public static let shared = ContextPipeline(store: .shared)

    private struct Item { let tab: String; let message: [String: Any]; let version: UInt64; let seq: UInt64 }
    private let store: BrowserContextStore
    private let queue = DispatchQueue(label: "thozha.context.pipeline", qos: .utility)
    private let lock = NSLock()
    private var pending: [String: [Item]] = [:]
    private var scheduled = false
    private var seq: UInt64 = 0
    public let maxPendingPerTab: Int
    public private(set) var coalesced: UInt64 = 0
    public private(set) var overflows: UInt64 = 0

    public init(store: BrowserContextStore, maxPendingPerTab: Int = 128) {
        self.store = store; self.maxPendingPerTab = maxPendingPerTab
    }

    /// Main-thread entry point: O(1) apart from coalescing scan of this tab's small backlog.
    public func submit(tab: String, message: [String: Any]) {
        let version = store.documentVersion(tab: tab)
        var overflowTab: String?
        lock.withLock {
            seq &+= 1
            var list = pending[tab] ?? []
            if (message["t"] as? String) == "snapshot" {
                let fr = (message["fr"] as? String) ?? ""
                let before = list.count
                list.removeAll { ($0.message["t"] as? String) == "snapshot" && (($0.message["fr"] as? String) ?? "") == fr }
                coalesced &+= UInt64(before - list.count)
            }
            if list.count >= maxPendingPerTab { list.removeAll(); overflows &+= 1; overflowTab = tab }
            list.append(Item(tab: tab, message: message, version: version, seq: seq))
            pending[tab] = list
            if !scheduled { scheduled = true; queue.async { [weak self] in self?.drain() } }
        }
        if let overflowTab { store.requestResync(tab: overflowTab) }
    }

    /// Waits until everything submitted so far has been applied (tests, and before a verifying read).
    /// Bounded: applies only messages submitted *before* this call (a watermark), so a continuous
    /// producer can never starve it. Equivalent to `consistent(within:)` with no deadline.
    public func flush() async { _ = await consistent(within: nil) }

    /// Applies every message submitted before this call. Returns false if `deadline` elapsed first;
    /// callers must then treat the context as stale and refuse to act (never act to meet a deadline).
    public func consistent(within deadline: Duration?) async -> Bool {
        let watermark = lock.withLock { seq }
        let work = Task<Bool, Never> {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                queue.async { self.drain(upTo: watermark); c.resume(returning: true) }
            }
        }
        guard let deadline else { return await work.value }
        return await withTaskGroup(of: Bool.self) { g in
            g.addTask { await work.value }
            g.addTask { try? await Task.sleep(for: deadline); return false }
            let first = await g.next() ?? false
            g.cancelAll(); return first
        }
    }

    public func pendingCount() -> Int { lock.withLock { pending.values.reduce(0) { $0 + $1.count } } }

    /// Background drain: one batch per queue turn, then yields so flush requests interleave.
    private func drain() {
        let more: Bool = {
            let batch = take(upTo: .max)
            for item in batch { store.ingest(tab: item.tab, message: item.message, expectedVersion: item.version) }
            return lock.withLock {
                let remaining = pending.values.contains { !$0.isEmpty }
                if !remaining { scheduled = false }
                return remaining
            }
        }()
        if more { queue.async { [weak self] in self?.drain() } }
    }

    private func drain(upTo watermark: UInt64) {
        let batch = take(upTo: watermark)
        for item in batch { store.ingest(tab: item.tab, message: item.message, expectedVersion: item.version) }
    }

    private func take(upTo watermark: UInt64) -> [Item] {
        lock.withLock {
            var out: [Item] = []
            for (tab, list) in pending {
                let (now, later) = (list.filter { $0.seq <= watermark }, list.filter { $0.seq > watermark })
                out += now; pending[tab] = later.isEmpty ? nil : later
            }
            return out.sorted { $0.seq < $1.seq }
        }
    }

    // MARK: Speculative preparation (side-effect free)

    private struct Prepared { let key: String; let generation: UInt64; let tab: String; let version: UInt64; let result: [String: Any] }
    private var prepared: Prepared?
    public private(set) var preparationHits: UInt64 = 0
    public private(set) var preparationDiscards: UInt64 = 0
    /// Prepared result existed for the current document but the model's query did not match it.
    public private(set) var preparationMisses: UInt64 = 0

    /// Cue words that make a partial utterance worth pre-resolving (multilingual, extensible).
    public static let referenceCues: Set<String> = [
        "this", "that", "it", "one", "first", "second", "third", "fourth", "fifth", "last", "next", "previous",
        "cheapest", "result", "product", "video", "link", "button", "black", "white", "red", "blue", "green",
        "idhu", "adhu", "indha", "andha", "mudhal", "rendavadhu", "moonavadhu", "yeh", "woh", "pehla", "doosra", "teesra",
        "இது", "அது", "இந்த", "அந்த", "यह", "वह", "पहला", "दूसरा",
    ]

    public static func looksReferential(_ text: String) -> Bool {
        let words = Set(TextNormalizer.normalize(text).split(separator: " ").map(String.init))
        return !words.isDisjoint(with: referenceCues)
    }

    /// Pre-resolves a reference for the in-progress utterance. Pure read: no focus, scroll, click or
    /// network. The result is kept only while `generation` and the document version stay current.
    public func prepare(phrase: String, generation: UInt64, isCurrent: @escaping @Sendable (UInt64) -> Bool) async {
        let key = TextNormalizer.normalize(phrase)
        guard !key.isEmpty, let doc = store.activeDocument() else { return }
        let r = await resolveReference(phrase)
        guard isCurrent(generation), (r["status"] as? String) != "stale", store.activeDocument().map({ $0 == doc }) == true else {
            lock.withLock { preparationDiscards &+= 1 }; return
        }
        lock.withLock { prepared = Prepared(key: key, generation: generation, tab: doc.tab, version: doc.version, result: r) }
    }

    /// Returns a prepared resolution for `phrase` only if it is for the same words, the same live
    /// document and a still-current generation; otherwise discards it.
    public func takePrepared(phrase: String, isCurrent: (UInt64) -> Bool) -> [String: Any]? {
        let key = TextNormalizer.normalize(phrase)
        let doc = store.activeDocument()
        return lock.withLock {
            guard let p = prepared else { return nil }
            guard isCurrent(p.generation), let doc, doc.tab == p.tab, doc.version == p.version else {
                prepared = nil; preparationDiscards &+= 1; return nil
            }
            // The model usually paraphrases the spoken words ("open the rose gold one" → "rose gold one").
            // Accept a query whose words are all contained in the prepared utterance (or vice versa).
            let qw = Set(key.split(separator: " ")), pw = Set(p.key.split(separator: " "))
            guard !key.isEmpty, p.key == key || key.hasSuffix(p.key) || p.key.hasSuffix(key) || qw.isSubset(of: pw) || pw.isSubset(of: qw) else {
                preparationMisses &+= 1; return nil
            }
            prepared = nil; preparationHits &+= 1
            var r = p.result; r["prepared"] = true; return r
        }
    }

    /// Correction, cancellation or a new turn: drop any speculative work immediately.
    public func discardPrepared() { lock.withLock { if prepared != nil { prepared = nil; preparationDiscards &+= 1 } } }

    // MARK: Asynchronous reference resolution

    /// Resolves "the third one", "the rose gold one", "this" off the main thread against an atomically
    /// read document version. If the active tab or its document changes before the result is used,
    /// it is returned as `stale` and must not be acted on.
    public func resolveReference(_ phrase: String) async -> [String: Any] {
        await flush()   // include every observation already received
        guard let before = store.activeDocument() else { return ["status": "none", "note": "No page is open."] }
        let store = self.store
        let result: [String: Any] = await withCheckedContinuation { c in
            queue.async { c.resume(returning: store.resolveReference(phrase)) }
        }
        guard let after = store.activeDocument(), after == before else {
            return ["status": "stale", "note": "The page changed while resolving that reference. Re-read the page before acting."]
        }
        var r = result; r["document_version"] = Int(truncatingIfNeeded: before.version)
        return r
    }
}

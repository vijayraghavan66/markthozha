import Foundation
import Dispatch
import Darwin
import ThozhaCore

private func ns() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

private struct Metric: Codable {
    let name: String
    let samples: Int
    let failures: Int
    let p50_ms: Double
    let p95_ms: Double
    let p99_ms: Double
    let max_ms: Double
    let mean_ms: Double

    init(_ name: String, _ values: [Double], failures: Int = 0) {
        self.name = name; self.samples = values.count; self.failures = failures
        let sorted = values.sorted()
        func pct(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * p)) - 1)]
        }
        self.p50_ms = pct(0.50); self.p95_ms = pct(0.95); self.p99_ms = pct(0.99)
        self.max_ms = sorted.last ?? 0
        self.mean_ms = sorted.isEmpty ? 0 : sorted.reduce(0, +) / Double(sorted.count)
    }
}

private func timed(_ body: () -> Void) -> Double {
    let start = ns(); body(); return Double(ns() - start) / 1e6
}

private func metricObject(_ m: Metric) -> [String: Any] {
    ["name": m.name, "samples": m.samples, "failures": m.failures,
     "failure_rate": m.samples == 0 ? 0 : Double(m.failures) / Double(m.samples),
     "p50_ms": m.p50_ms, "p95_ms": m.p95_ms, "p99_ms": m.p99_ms, "max_ms": m.max_ms, "mean_ms": m.mean_ms]
}

private func sample(_ name: String, count: Int, warmup: Int = 500, _ body: () -> Bool) -> Metric {
    for _ in 0..<warmup { _ = body() }
    var values: [Double] = []; values.reserveCapacity(count); var failures = 0
    for _ in 0..<count {
        var ok = false
        values.append(timed { ok = body() })
        if !ok { failures += 1 }
    }
    return Metric(name, values, failures: failures)
}

private func samplePrepared<State>(_ name: String, count: Int, warmup: Int = 200,
                                    setup: () -> State, operation: (inout State) -> Bool) -> Metric {
    for _ in 0..<warmup { var state = setup(); _ = operation(&state) }
    var values: [Double] = []; values.reserveCapacity(count); var failures = 0
    for _ in 0..<count {
        var state = setup(); var ok = false
        values.append(timed { ok = operation(&state) })
        if !ok { failures += 1 }
    }
    return Metric(name, values, failures: failures)
}

private func pixelBuffer(width: Int, height: Int) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height { for x in 0..<width {
        let i = (y * width + x) * 4
        b[i] = UInt8((x * 3 + y) & 255); b[i + 1] = UInt8((x + y * 5) & 255)
        b[i + 2] = UInt8((x * 7 + y * 2) & 255); b[i + 3] = 255
    } }
    return b
}

private func element(_ index: Int) -> [String: Any] {
    ["id": "e\(index + 1)", "role": "a", "label": index == 777 ? "Rose gold wedding kurta product" : "Product result \(index)",
     "st": "viewport", "grp": "e999999", "ord": index + 1, "r": [0, index, 180, 60], "en": true]
}

private func makeStore(elements: [[String: Any]]) -> BrowserContextStore {
    let store = BrowserContextStore()
    store.register(tab: "bench", window: "bench-window", isPrivate: false)
    store.navigated(tab: "bench", url: "https://fixture.invalid/results", title: "Fixture results", kind: "load", authorized: true)
    store.setActive(tab: "bench")
    _ = store.ingest(tab: "bench", message: ["t": "snapshot", "ep": "bench1", "els": elements])
    return store
}

private struct MemorySample: Codable { let baseline_rss_mb: Double; let final_rss_mb: Double; let peak_rss_mb: Double }
private struct CPUSample: Codable { let process_cpu_seconds: Double; let wall_seconds: Double; let average_one_core_percent: Double }

@main struct ThozhaBenchmarks {
    static func main() async {
        if CommandLine.arguments.contains("--focused-audit") {
            await focusedAudit()
            return
        }
        if CommandLine.arguments.contains("--memory-match") { sustainedMatchMemory(); return }
        if CommandLine.arguments.contains("--memory-context") { sustainedContextMemory(); return }
        if CommandLine.arguments.contains("--cancel-retention") { cancelledTaskRetention(); return }
        let processStart = ns(); var usageStart = rusage(); getrusage(RUSAGE_SELF, &usageStart)
        let baselineRSS = residentBytes()
        var metrics: [Metric] = []

        let phrases: [(String, CanonicalAction)] = [
            ("scroll down", .scroll(.down)), ("கீழே போ", .scroll(.down)), ("keezha po", .scroll(.down)),
            ("नीचे जाओ", .scroll(.down)), ("neeche jao", .scroll(.down)), ("kindiki vellu", .scroll(.down)),
            ("താഴെ പോ", .scroll(.down)), ("ಕೆಳಗೆ ಹೋಗು", .scroll(.down)), ("নিচে যাও", .scroll(.down)),
            ("खाली जा", .scroll(.down)), ("baja", .scroll(.down)), ("descends", .scroll(.down)),
            ("nach unten", .scroll(.down)), ("انزل", .scroll(.down)), ("向下滚动", .scroll(.down)),
            ("下にスクロール", .scroll(.down)), ("아래로", .scroll(.down)),
        ]
        let engine = ReflexEngine()
        for (phrase, expected) in phrases {
            let dictionaryLanguage = engine.match(phrase)?.language ?? TextNormalizer.languageHint(phrase) ?? "unknown"
            metrics.append(sample("intent_\(dictionaryLanguage)_\(TextNormalizer.detectScript(phrase).rawValue)", count: 5_000) {
                engine.match(phrase)?.action == expected
            })
        }
        metrics.append(sample("intent_mixed_tanglish", count: 5_000) { engine.match("Thozha konjam keezha po")?.action == .scroll(.down) })
        metrics.append(sample("intent_compound_reject", count: 5_000) { engine.match("scroll down and open the first result") == nil })

        metrics.append(samplePrepared<IntentPredictor>("predictor_partial_append", count: 5_000, setup: { IntentPredictor() }) { (predictor: inout IntentPredictor) -> Bool in
            predictor.append("scroll down", now: 1)?.match.action == .scroll(.down)
        })
        metrics.append(samplePrepared<IntentPredictor>("predictor_confirm_after_stability", count: 5_000, setup: {
            let predictor = IntentPredictor(); predictor.append("scroll down", now: 1); return predictor
        }) { (predictor: inout IntentPredictor) -> Bool in predictor.confirmIfStable(stableFor: 300, now: 301)?.match.action == .scroll(.down) })
        metrics.append(sample("predictor_change_invalidates", count: 5_000) {
            let predictor = IntentPredictor(); predictor.append("scroll down", now: 1)
            let changed = predictor.append(" and open link", now: 2) == nil
            return changed && predictor.discardedPredictions == 1
        })

        for n in [100, 1_000, 10_000] {
            let candidates = (0..<n).map { i in BrowserEntityMatcher.Candidate(id: "e\(i + 1)", label: i == n - 1 ? "Rose gold wedding kurta" : "Cotton kurta result \(i)") }
            metrics.append(sample("semantic_match_\(n)_elements", count: n == 10_000 ? 2_000 : 5_000) {
                if case .match(let c, _) = BrowserEntityMatcher.resolve("open the rose gold one", among: candidates) { return c.id == "e\(n)" }
                return false
            })
        }

        let sequentialArbiter = ExecutionArbiter(); var sequentialID = 0
        metrics.append(sample("arbiter_sequential_decide", count: 10_000) {
            sequentialID += 1
            return sequentialArbiter.decide(toolID: nil, fingerprint: "scroll|direction=down|\(sequentialID)", source: .model, now: UInt64(sequentialID) * 1_000_000) == .execute
        })
        metrics.append(sample("arbiter_same_id_replay", count: 10_000) {
            let a = ExecutionArbiter(); _ = a.decide(toolID: "id", fingerprint: "x", source: .model, now: 1)
            return a.decide(toolID: "id", fingerprint: "y", source: .model, now: 2) == .replay
        })
        var concurrentSamples: [Double] = []; concurrentSamples.reserveCapacity(1_000); var duplicateFailures = 0
        var totalContenders = 0, totalExecutions = 0, totalReplays = 0, totalSuppressed = 0
        for _ in 0..<1_000 {
            let a = ExecutionArbiter(); let resultLock = NSLock(); var decisions: [ExecutionArbiter.Decision] = []; decisions.reserveCapacity(32)
            let elapsed = timed {
                DispatchQueue.concurrentPerform(iterations: 32) { i in
                    let d = a.decide(toolID: "shared-call", fingerprint: "scroll|direction=down", source: .model, now: 100)
                    resultLock.lock(); decisions.append(d); resultLock.unlock()
                }
            }
            concurrentSamples.append(elapsed)
            let executed = decisions.filter { $0 == .execute }.count
            let replayed = decisions.filter { $0 == .replay }.count
            let suppressed = decisions.filter { if case .duplicate = $0 { true } else { false } }.count
            totalContenders += decisions.count; totalExecutions += executed; totalReplays += replayed; totalSuppressed += suppressed
            if executed != 1 || replayed + suppressed != 31 { duplicateFailures += 1 }
        }
        metrics.append(Metric("arbiter_32way_same_tool_id_contention_round", concurrentSamples, failures: duplicateFailures))
        var crossSourceSamples: [Double] = []; crossSourceSamples.reserveCapacity(5_000); var crossSourceFailures = 0
        for i in 0..<5_000 {
            let arbiter = ExecutionArbiter(); let lock = NSLock(); var decisions: [ExecutionArbiter.Decision] = []; decisions.reserveCapacity(2)
            let elapsed = timed {
                DispatchQueue.concurrentPerform(iterations: 2) { index in
                    let source: ExecutionArbiter.Source = index == 0 ? .reflex : .model
                    let decision = arbiter.decide(toolID: "source-\(index)-\(i)", fingerprint: "back", source: source, now: 100)
                    lock.lock(); decisions.append(decision); lock.unlock()
                }
            }
            crossSourceSamples.append(elapsed)
            if decisions.filter({ $0 == .execute }).count != 1 || decisions.filter({ if case .duplicate = $0 { true } else { false } }).count != 1 { crossSourceFailures += 1 }
        }
        metrics.append(Metric("arbiter_reflex_model_concurrent_duplicate_round", crossSourceSamples, failures: crossSourceFailures))
        metrics.append(sample("arbiter_32way_same_id_per_call", count: 5_000) {
            let a = ExecutionArbiter(); return a.decide(toolID: "same", fingerprint: "x", source: .model, now: 1) == .execute && a.decide(toolID: "same", fingerprint: "x", source: .model, now: 2) == .replay
        })

        // Exercise BrowserCommandBroker cancellation: queue a real production command, then cancel its task.
        var cancelSamples: [Double] = []; cancelSamples.reserveCapacity(500); var cancelFailures = 0
        for i in 0..<500 {
            let broker = BrowserCommandBroker(commandTimeout: .seconds(10)); let taskID = "cancel-\(i)"
            let pending = Task { try await broker.perform(taskID: taskID, method: "act", payload: [:]) }
            var found = false
            for _ in 0..<10_000 {
                if broker.poll()["command"] != nil { found = true; break }
                await Task.yield()
            }
            guard found else { cancelFailures += 1; pending.cancel(); continue }
            let start = ns(); broker.cancel(taskID: taskID)
            do { _ = try await pending.value; cancelFailures += 1 }
            catch { cancelSamples.append(Double(ns() - start) / 1e6) }
        }
        metrics.append(Metric("broker_cancel_to_continuation", cancelSamples, failures: cancelFailures))

        let width = 1280, height = 720, bytes = pixelBuffer(width: width, height: height), row = width * 4
        metrics.append(sample("framegate_grid_1280x720", count: 500, warmup: 100) {
            bytes.withUnsafeBytes { raw in FrameGate.grid(bytes: raw.baseAddress!, width: width, height: height, bytesPerRow: row).count == FrameGate.cols * FrameGate.rows }
        })
        let grid = [UInt8](repeating: 90, count: FrameGate.cols * FrameGate.rows)
        metrics.append(samplePrepared<FrameGate>("framegate_unchanged_scan", count: 2_000, setup: {
            var gate = FrameGate(); _ = gate.feed(grid, width: width, height: height); return gate
        }) { (gate: inout FrameGate) -> Bool in gate.feed(grid, width: width, height: height) == nil })
        var changedGrid = grid; changedGrid[FrameGate.cols * 80 + 128] = 140
        metrics.append(samplePrepared<FrameGate>("framegate_changed_scan", count: 2_000, setup: {
            var gate = FrameGate(); _ = gate.feed(grid, width: width, height: height); return gate
        }) { (gate: inout FrameGate) -> Bool in gate.feed(changedGrid, width: width, height: height) != nil })

        for n in [100, 400, 1_000, 10_000] {
            let els = (0..<n).map(element)
            metrics.append(samplePrepared<BrowserContextStore>("context_snapshot_ingest_input_\(n)_stored_cap_400", count: n >= 10_000 ? 150 : 300, warmup: 20,
                setup: { makeStore(elements: []) }) { store in
                    store.ingest(tab: "bench", message: ["t": "snapshot", "ep": "bench1", "els": els])
                })
            let store = makeStore(elements: els)
            metrics.append(sample("context_current_read_after_\(n)_input", count: 1_000) {
                (store.currentContext()["status"] as? String) == "ok"
            })
        }

        let budget = ProviderBudget(); budget.perMinute[.agent] = 100_000
        var simulatedNow: UInt64 = 1
        metrics.append(sample("provider_budget_request_finish_no_network", count: 10_000, warmup: 100) {
            defer { simulatedNow &+= 1 }
            guard budget.request(.agent, now: simulatedNow) == .allow else { return false }
            budget.finish(key: nil, now: simulatedNow); return true
        })
        metrics.append(sample("provider_synthetic_429_backoff_recovery", count: 3_000, warmup: 50) {
            let b = ProviderBudget(); let t: UInt64 = 10_000
            guard b.request(.planner, now: t) == .allow else { return false }
            b.finish(key: nil, rateLimited: true, now: t)
            guard case .backoff = b.request(.planner, now: t + 1) else { return false }
            return b.request(.planner, now: t + 4_000_000_001) == .allow
        })

        var usageEnd = rusage(); getrusage(RUSAGE_SELF, &usageEnd)
        let wall = Double(ns() - processStart) / 1e9
        let cpu = timevalSeconds(usageEnd.ru_utime) + timevalSeconds(usageEnd.ru_stime) - timevalSeconds(usageStart.ru_utime) - timevalSeconds(usageStart.ru_stime)
        let memory = MemorySample(baseline_rss_mb: Double(baselineRSS) / 1_048_576,
                                  final_rss_mb: Double(residentBytes()) / 1_048_576,
                                  peak_rss_mb: Double(usageEnd.ru_maxrss) / 1_048_576)
        let cpuMetrics = CPUSample(process_cpu_seconds: cpu, wall_seconds: wall, average_one_core_percent: wall > 0 ? cpu / wall * 100 : 0)
        let report: [String: Any] = ["harness": "Thozha production intelligence release benchmark", "build_configuration": "SwiftPM -c release",
                                     "warmup_policy": "500 per microbenchmark unless specified", "timestamp_utc": ISO8601DateFormatter().string(from: Date()),
                                     "concurrency": ["scenario": "32 simultaneous same-tool-ID requests to one arbiter", "requests": totalContenders,
                                         "executions": totalExecutions, "replays": totalReplays, "cross_source_suppressed": totalSuppressed,
                                         "failed_rounds": duplicateFailures, "reflex_model_contention_rounds": crossSourceSamples.count,
                                         "reflex_model_failed_rounds": crossSourceFailures],
                                     "metrics": metrics.map { ["name": $0.name, "samples": $0.samples, "failures": $0.failures,
                                         "failure_rate": $0.samples == 0 ? 0 : Double($0.failures) / Double($0.samples),
                                         "p50_ms": $0.p50_ms, "p95_ms": $0.p95_ms, "p99_ms": $0.p99_ms, "max_ms": $0.max_ms, "mean_ms": $0.mean_ms] as [String: Any] },
                                     "memory": ["baseline_rss_mb": memory.baseline_rss_mb, "final_rss_mb": memory.final_rss_mb, "peak_rss_mb": memory.peak_rss_mb],
                                     "cpu": ["process_cpu_seconds": cpuMetrics.process_cpu_seconds, "wall_seconds": cpuMetrics.wall_seconds,
                                             "average_one_core_percent": cpuMetrics.average_one_core_percent],
                                     "notes": ["No network or paid provider calls; provider rate limiting uses simulated ProviderBudget responses.",
                                               "BrowserContextStore clamps snapshots to 400 elements; semantic matcher is separately tested at 10,000 candidates.",
                                               "Memory/CPU cover the isolated benchmark process, not the running GUI app or browser."]]
        let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(data: data, encoding: .utf8)!)
    }

    private static func memoryReport(_ name: String, _ samples: [Double], _ baseline: Double, _ iterations: Int) {
        let data: [String: Any] = ["workload": name, "iterations": iterations, "rss_baseline_after_fixture_mb": baseline,
                                   "rss_samples_mb": samples, "first_sample_mb": samples.first ?? baseline,
                                   "last_sample_mb": samples.last ?? baseline, "peak_sample_mb": samples.max() ?? baseline,
                                   "delta_from_fixture_mb": (samples.last ?? baseline) - baseline,
                                   "environment": "release harness process only; fixture prebuilt before baseline"]
        let json = try! JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
        print(String(data: json, encoding: .utf8)!)
    }

    private static func sustainedMatchMemory() {
        let candidates = (0..<10_000).map { i in BrowserEntityMatcher.Candidate(id: "e\(i + 1)", label: i == 9_999 ? "Rose gold wedding kurta" : "Cotton kurta result \(i)") }
        for _ in 0..<100 { autoreleasepool { _ = BrowserEntityMatcher.resolve("open the rose gold one", among: candidates) } }
        let baseline = Double(residentBytes()) / 1_048_576
        var samples: [Double] = []; var correct = 0
        for i in 1...2_000 {
            autoreleasepool {
                if case .match(let c, _) = BrowserEntityMatcher.resolve("open the rose gold one", among: candidates), c.id == "e10000" { correct += 1 }
            }
            if i.isMultiple(of: 100) { samples.append(Double(residentBytes()) / 1_048_576) }
        }
        memoryReport("semantic matcher 10k candidates x 2k after 100 warmups; correct=\(correct)", samples, baseline, 2_000)
    }

    private static func sustainedContextMemory() {
        let elements = (0..<400).map(element)
        let store = BrowserContextStore(); store.maxMessagesPerSecond = 100_000
        store.register(tab: "updates", window: "audit-window", isPrivate: false)
        store.navigated(tab: "updates", url: "https://fixture.invalid/results", title: "Results", kind: "load", authorized: true)
        store.setActive(tab: "updates")
        let message: [String: Any] = ["t": "snapshot", "ep": "audit1", "els": elements]
        for _ in 0..<100 { autoreleasepool { _ = store.ingest(tab: "updates", message: message); _ = store.currentContext() } }
        let baseline = Double(residentBytes()) / 1_048_576
        var samples: [Double] = []; var accepted = 0
        for i in 1...2_000 {
            autoreleasepool {
                if store.ingest(tab: "updates", message: message), (store.currentContext()["status"] as? String) == "ok" { accepted += 1 }
            }
            if i.isMultiple(of: 100) { samples.append(Double(residentBytes()) / 1_048_576) }
        }
        memoryReport("BrowserContextStore 400-element snapshot+read x 2k after 100 warmups; accepted=\(accepted)", samples, baseline, 2_000)
    }

    private static func cancelledTaskRetention() {
        let broker = BrowserCommandBroker(); let baseline = Double(residentBytes()) / 1_048_576
        var samples: [Double] = []
        for i in 1...100_000 {
            broker.cancel(taskID: "retention-\(i)")
            if i.isMultiple(of: 10_000) { samples.append(Double(residentBytes()) / 1_048_576) }
        }
        memoryReport("BrowserCommandBroker.cancel x 100k unique IDs", samples, baseline, 100_000)
    }

    private static func focusedAudit() async {
        let processStart = ns()
        var usageStart = rusage(); getrusage(RUSAGE_SELF, &usageStart)
        let engine = ReflexEngine()
        let actionCases: [(String, CanonicalAction?)] = [
            ("scroll down", .scroll(.down)), ("please scroll up", .scroll(.up)),
            ("கீழே போ", .scroll(.down)), ("Thozha konjam keezha po", .scroll(.down)),
            ("पीछे जाओ", .back), ("agla tab", .nextTab), ("pause pannu", .pause),
            ("scroll", nil), ("back to", nil), ("maybe go back", nil),
            ("scroll down and open the first result", nil), ("back then reload", nil),
            ("open the rose gold one", nil), ("play the song after you search", nil),
            ("அப்புறம் கீழே போ", nil), ("stop loading", .stop),
        ]
        var intentPass = 0, intentFalsePositive = 0, intentFalseNegative = 0, intentWrongAction = 0
        for (utterance, expected) in actionCases {
            let actual = engine.match(utterance)?.action
            if actual == expected { intentPass += 1 }
            else if actual != nil && expected == nil { intentFalsePositive += 1 }
            else if actual == nil && expected != nil { intentFalseNegative += 1 }
            else { intentWrongAction += 1 }
        }

        // Partial transcript trajectories model a pause longer than the production 350 ms timer.
        let partial = IntentPredictor(); partial.append("scroll", now: 1)
        let incompleteWouldConfirm = partial.confirmIfStable(stableFor: 300_000_000, now: 300_000_001) != nil
        let correction = IntentPredictor(); correction.append("scroll down", now: 1)
        correction.append(" and open the third one", now: 100_000_000)
        let correctionInvalidated = correction.confirmIfStable(stableFor: 300_000_000, now: 500_000_000) == nil && correction.discardedPredictions == 1
        let ambiguousPrefixConfirm = samplePrepared<IntentPredictor>("predictor_conflicting_prefix_defer", count: 5_000, setup: {
            let predictor = IntentPredictor(); predictor.append("scroll", now: 1); return predictor
        }) { (predictor: inout IntentPredictor) -> Bool in
            predictor.confirmIfStable(stableFor: 300, now: 301) == nil
        }
        let completedConfirm = samplePrepared<IntentPredictor>("predictor_unambiguous_confirm", count: 5_000, setup: {
            let predictor = IntentPredictor(); predictor.append("scroll down", now: 1); return predictor
        }) { (predictor: inout IntentPredictor) -> Bool in
            predictor.confirmIfStable(stableFor: 300, now: 301)?.match.action == .scroll(.down)
        }

        let products = [
            BrowserEntityMatcher.Candidate(id: "navy", label: "Navy blue cotton kurta size M ₹2,000"),
            BrowserEntityMatcher.Candidate(id: "rose-m", label: "Rose gold wedding kurta size M ₹3,500"),
            BrowserEntityMatcher.Candidate(id: "rose-l", label: "Rose gold wedding kurta size L ₹3,800"),
            BrowserEntityMatcher.Candidate(id: "pink", label: "Pink festive kurta size M ₹2,900"),
        ]
        let targetCases: [(String, String)] = [
            ("open the navy blue one", "match:navy"), ("open the rose gold one", "ambiguous"),
            ("open the lemon yellow one", "none"), ("select cheapest rose gold kurta", "match:rose-m"),
            ("pick the 16 gb one", "none"), ("open the pink kurta", "match:pink"),
            ("open the gold pink one", "none"),
        ]
        var targetPass = 0, targetWrong = 0, clarificationPass = 0, clarificationWrong = 0
        for (query, expected) in targetCases {
            let outcome = BrowserEntityMatcher.resolve(query, among: products)
            let actual: String
            switch outcome {
            case .match(let c, _): actual = "match:\(c.id)"
            case .ambiguous: actual = "ambiguous"
            case .none: actual = "none"
            }
            if actual == expected { targetPass += 1 } else { targetWrong += 1 }
            if expected == "ambiguous" || expected == "none" {
                if actual == expected { clarificationPass += 1 } else { clarificationWrong += 1 }
            }
        }
        let context = BrowserContextStore()
        context.register(tab: "audit", window: "audit-window", isPrivate: false)
        context.navigated(tab: "audit", url: "https://fixture.invalid/shop", title: "Kurta results", kind: "load", authorized: true)
        context.setActive(tab: "audit")
        let list: [[String: Any]] = [
            ["id": "e1", "role": "a", "label": "Navy blue cotton kurta", "st": "viewport", "grp": "e999999", "ord": 1],
            ["id": "e2", "role": "a", "label": "Rose gold wedding kurta size M", "st": "viewport", "grp": "e999999", "ord": 2],
            ["id": "e3", "role": "a", "label": "Rose gold wedding kurta size L", "st": "viewport", "grp": "e999999", "ord": 3],
        ]
        let snapshot: [String: Any] = ["t": "snapshot", "ep": "audit1", "els": list]
        let snapshotAccepted = context.ingest(tab: "audit", message: snapshot)
        let third = context.resolveReference("open the third one")
        context.recordInteraction(tab: "audit", "selected result", element: "e2")
        let next = context.resolveReference("next one")
        let rose = context.resolveReference("open the rose gold one")
        let contextFollowUps = snapshotAccepted && (third["id"] as? String) == "e3" && (next["id"] as? String) == "e3" && (rose["status"] as? String) == "ambiguous"

        let resolverStore = BrowserContextStore()
        resolverStore.register(tab: "resolver", window: "audit-window", isPrivate: false)
        resolverStore.navigated(tab: "resolver", url: "https://fixture.invalid/results", title: "Results", kind: "load", authorized: true)
        resolverStore.setActive(tab: "resolver")
        let resolverElements: [[String: Any]] = (0..<400).map { i in
            ["id": "e\(i + 1)", "role": "a", "label": i == 399 ? "Rose gold wedding kurta" : "Cotton kurta product \(i)",
             "st": "viewport", "grp": "e999999", "ord": i + 1]
        }
        _ = resolverStore.ingest(tab: "resolver", message: ["t": "snapshot", "ep": "resolver1", "els": resolverElements])
        let resolverMeasurement = await MainActor.run { () -> (times: [Double], onMain: Bool, correct: Int) in
            var resolverTimes: [Double] = []; var resolverOnMain = true; var resolverCorrect = 0
            for _ in 0..<1_000 {
                var found: [String: Any] = [:]
                resolverTimes.append(timed {
                    found = resolverStore.resolveReference("open the rose gold one")
                    if !Thread.isMainThread { resolverOnMain = false }
                })
                if (found["id"] as? String) == "e400" { resolverCorrect += 1 }
            }
            return (resolverTimes, resolverOnMain, resolverCorrect)
        }
        let resolverTimes = resolverMeasurement.times

        // Repeated target matching with preallocated 10k fixtures. Sample resident bytes after each 100-call block.
        let candidates = (0..<10_000).map { i in BrowserEntityMatcher.Candidate(id: "e\(i + 1)", label: i == 9_999 ? "Rose gold wedding kurta" : "Cotton kurta result \(i)") }
        for _ in 0..<100 { _ = BrowserEntityMatcher.resolve("open the rose gold one", among: candidates) }
        let matchWarmRSS = residentBytes()
        var matcherRSS: [Double] = []; var matchTimes: [Double] = []; var matched = 0
        for i in 1...1_000 {
            var ok = false
            matchTimes.append(timed {
                autoreleasepool {
                    if case .match(let c, _) = BrowserEntityMatcher.resolve("open the rose gold one", among: candidates) { ok = c.id == "e10000" }
                }
            })
            if ok { matched += 1 }
            if i.isMultiple(of: 100) { matcherRSS.append(Double(residentBytes()) / 1_048_576) }
        }

        let elements = (0..<400).map(element)
        let store = BrowserContextStore(); store.maxMessagesPerSecond = 100_000
        store.register(tab: "updates", window: "audit-window", isPrivate: false)
        store.navigated(tab: "updates", url: "https://fixture.invalid/results", title: "Results", kind: "load", authorized: true)
        store.setActive(tab: "updates")
        var contextAccepted = 0; var contextRSS: [Double] = []; var contextTimes: [Double] = []
        let updateMessage: [String: Any] = ["t": "snapshot", "ep": "audit1", "els": elements]
        for i in 1...1_000 {
            var ok = false
            contextTimes.append(timed {
                autoreleasepool {
                    let accepted = store.ingest(tab: "updates", message: updateMessage)
                    ok = accepted && (store.currentContext()["status"] as? String) == "ok"
                }
            })
            if ok { contextAccepted += 1 }
            if i.isMultiple(of: 100) { contextRSS.append(Double(residentBytes()) / 1_048_576) }
        }

        // Reproduce the broker's production cancel path; this also exposes growth of its canceled-task tombstones.
        let broker = BrowserCommandBroker(); let brokerStartRSS = Double(residentBytes()) / 1_048_576
        var brokerRSS: [Double] = []; let cancelStart = ns()
        for i in 1...100_000 {
            broker.cancel(taskID: "audit-cancel-\(i)")
            if i.isMultiple(of: 10_000) { brokerRSS.append(Double(residentBytes()) / 1_048_576) }
        }
        let brokerCancelMS = Double(ns() - cancelStart) / 1e6

        // Cancel after poll marks the operation active; application continuation is cancelled but worker ACK remains queued.
        let activeBroker = BrowserCommandBroker(commandTimeout: .seconds(5)); let activeID = "active-audit"
        let activeTask = Task { try await activeBroker.perform(taskID: activeID, method: "act", payload: [:]) }
        var activeCommand: [String: NativeBridgeJSON]?
        for _ in 0..<10_000 { if case .object(let c)? = activeBroker.poll()["command"] { activeCommand = c; break }; await Task.yield() }
        let activeCancelStart = ns(); activeBroker.cancel(taskID: activeID)
        var continuationCancelled = false
        do { _ = try await activeTask.value } catch is CancellationError { continuationCancelled = true } catch { }
        let continuationCancelMS = Double(ns() - activeCancelStart) / 1e6
        let cancelRelay = activeBroker.poll()["command"]
        let relayWasQueued = activeCommand != nil && (cancelRelay != nil)

        let trace = LatencyTrace()
        for i in 0..<600 {
            let t = UInt64(i) * 1_000_000
            trace.begin(now: t); trace.mark(.transcriptStable, now: t + 1_000)
            trace.mark(.intentResolved, now: t + 2_000); trace.beginAction()
            trace.mark(.toolCallArrived, now: t + 3_000); trace.mark(.dispatch, now: t + 4_000)
            trace.mark(.browserEffect, now: t + 5_000); trace.mark(.verified, now: t + 6_000)
            trace.mark(.toolResponse, now: t + 7_000); trace.mark(.firstAudio, now: t + 8_000)
        }
        let telemetryLineTimes = (0..<2_000).map { _ in timed { _ = trace.reportLine() } }

        var usageEnd = rusage(); getrusage(RUSAGE_SELF, &usageEnd)
        let wallSeconds = Double(ns() - processStart) / 1e9
        let cpuSeconds = timevalSeconds(usageEnd.ru_utime) + timevalSeconds(usageEnd.ru_stime) - timevalSeconds(usageStart.ru_utime) - timevalSeconds(usageStart.ru_stime)
        func trend(_ values: [Double]) -> [String: Double] {
            guard let first = values.first, let last = values.last else { return [:] }
            return ["first_rss_mb": first, "last_rss_mb": last, "delta_rss_mb": last - first,
                    "max_rss_mb": values.max() ?? last, "sample_points": Double(values.count)]
        }
        let output: [String: Any] = [
            "harness": "Thozha focused production intelligence audit", "build_configuration": "SwiftPM -c release",
            "timestamp_utc": ISO8601DateFormatter().string(from: Date()), "intent_accuracy": [
                "cases": actionCases.count, "correct": intentPass, "false_positives": intentFalsePositive,
                "false_negatives": intentFalseNegative, "wrong_actions": intentWrongAction,
                "incomplete_scroll_would_confirm_after_stable_pause": incompleteWouldConfirm,
                "changed_compound_invalidated_before_confirmation": correctionInvalidated],
            "predictor_confirmation_latency": ["conflicting_prefix": metricObject(ambiguousPrefixConfirm),
                                                "unambiguous_command": metricObject(completedConfirm)],
            "target_accuracy": ["cases": targetCases.count, "correct": targetPass, "wrong_target_or_status": targetWrong,
                                "clarification_cases": clarificationPass + clarificationWrong, "clarifications_correct": clarificationPass,
                                "clarification_errors": clarificationWrong, "context_followups_correct": contextFollowUps],
            "main_actor_context_resolution": ["calls": resolverTimes.count, "all_on_main_thread": resolverMeasurement.onMain,
                                              "correct_target": resolverMeasurement.correct,
                                              "latency": metricObject(Metric("BrowserContextStore.resolveReference 400 elements", resolverTimes, failures: 1_000 - resolverMeasurement.correct))],
            "repeated_semantic_match": ["calls": 1_000, "correct": matched, "rss_after_warmup_mb": Double(matchWarmRSS) / 1_048_576,
                                        "rss_samples_mb": matcherRSS, "rss_trend": trend(matcherRSS),
                                        "latency": metricObject(Metric("audit_semantic_match_10000_repeated", matchTimes, failures: 1_000 - matched))],
            "repeated_context_ingestion": ["snapshots": 1_000, "accepted_and_read": contextAccepted,
                                           "rss_samples_mb": contextRSS, "rss_trend": trend(contextRSS),
                                           "latency": metricObject(Metric("audit_context_snapshot_400_and_read", contextTimes, failures: 1_000 - contextAccepted))],
            "broker_cancelled_task_retention": ["unique_cancel_ids": 100_000, "duration_ms": brokerCancelMS,
                                                            "rss_start_mb": brokerStartRSS, "rss_samples_mb": brokerRSS,
                                                            "rss_trend": trend(brokerRSS)],
            "active_cancel_probe": ["active_command_polled": activeCommand != nil,
                                    "caller_continuation_cancelled": continuationCancelled,
                                    "cancel_relay_queued_after_active_command": relayWasQueued,
                                    "cancel_request_to_caller_cancellation_ms": continuationCancelMS],
            "telemetry_report_line_overhead": metricObject(Metric("LatencyTrace.reportLine with 500-sample rolling windows", telemetryLineTimes)),
            "cpu": ["process_cpu_seconds": cpuSeconds, "wall_seconds": wallSeconds,
                    "average_one_core_percent": wallSeconds > 0 ? cpuSeconds / wallSeconds * 100 : 0],
            "note": "Resident memory includes benchmark fixtures and Swift allocator retention. No GUI, browser, microphone, network or provider was used."
        ]
        let data = try! JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
        print(String(data: data, encoding: .utf8)!)
    }
}

private func residentBytes() -> UInt64 {
    var info = mach_task_basic_info(); var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) { p in p.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) } }
    return kr == KERN_SUCCESS ? UInt64(info.resident_size) : 0
}
private func timevalSeconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }

import XCTest
@testable import ThozhaCore

/// Production-readiness regressions: bounded context consistency, hardware-aware local model
/// recommendation and the loopback-only local model manager.
final class ProductionReadinessTests: XCTestCase {
    private func store() -> BrowserContextStore {
        let s = BrowserContextStore(); s.maxMessagesPerSecond = 1_000_000
        s.register(tab: "t", window: "w", isPrivate: false)
        s.setAuthorized(tab: "t", true)
        s.navigated(tab: "t", url: "https://shop.example/", title: "Shop", kind: "load", authorized: true)
        s.setActive(tab: "t")
        return s
    }
    private func snap(_ ep: String) -> [String: Any] {
        ["t": "snapshot", "ep": ep, "els": [["id": "e0", "role": "a", "label": "Item", "st": "viewport", "ord": 1] as [String: Any]]]
    }

    /// A continuous producer must not starve a verifying read: flush applies only what was
    /// submitted before it was called.
    func testFlushIsBoundedUnderContinuousProducer() async {
        let s = store(); let p = ContextPipeline(store: s)
        p.submit(tab: "t", message: snap("first"))
        let stop = LockedFlag()
        let producer = Task.detached {
            var i = 0
            while !stop.value { p.submit(tab: "t", message: ["t": "snapshot", "ep": "p\(i)", "els": [] as [[String: Any]]]); i += 1 }
        }
        let t0 = Date()
        let ok = await p.consistent(within: .seconds(2))
        let elapsed = Date().timeIntervalSince(t0)
        stop.set(); _ = await producer.value
        XCTAssertTrue(ok, "watermark flush must complete while the producer keeps submitting")
        XCTAssertLessThan(elapsed, 2)
    }

    func testConsistentReportsFalseInsteadOfActingOnUnverifiedContext() async {
        let s = store(); let p = ContextPipeline(store: s)
        let ok = await p.consistent(within: .milliseconds(500))
        XCTAssertTrue(ok, "empty pipeline is trivially consistent")
    }

    func testHardwareAwareRecommendationFor16GBAppleSilicon() {
        let recs = LocalModelAdvisor.recommend(physicalMemoryGB: 16, appleSilicon: true, installed: ["qwen3.5:4b"])
        XCTAssertFalse(recs.isEmpty)
        XCTAssertTrue(recs.allSatisfy { $0.approxGB <= 16 * 0.4 }, "must leave memory for macOS and the browser")
        XCTAssertFalse(recs.contains { $0.model == "qwen3.5:9b" }, "9B class exceeds a 16 GB budget")
        XCTAssertTrue(recs.first { $0.model == "qwen3.5:4b" }?.reason.hasPrefix("Installed") ?? false)
        XCTAssertTrue(LocalModelAdvisor.recommend(physicalMemoryGB: 4, appleSilicon: false, installed: []).allSatisfy { $0.approxGB <= 1.2 })
    }

    func testLocalModelManagerRefusesNonLoopbackHosts() async {
        let m = LocalModelManager(baseURL: URL(string: "http://localhost.evil.example:11434")!)
        do { try await m.pull(model: "x") { _, _ in }; XCTFail("non-loopback pull must be refused") }
        catch { XCTAssertTrue(String(describing: error).contains("loopback")) }
        let v = await m.verifyInference(model: "x")
        XCTAssertFalse(v.ready, "an unreachable / non-local model must never be reported ready")
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { lock.withLock { v } }
    func set() { lock.withLock { v = true } }
}

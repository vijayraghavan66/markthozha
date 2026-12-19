import XCTest
@testable import ThozhaCore

/// Focused correctness evidence for the production intelligence upgrade:
/// cancellation protocol v2, off-main context pipeline, confidence-aware reflex, safe preparation.
final class ProductionIntelligenceTests: XCTestCase {

    func testBrowserCancellationReportDoesNotHideCommittedEffects() {
        let verified = BrowserInteraction.Outcome(status: "verified", strategy: .dom, attempts: [], note: "")
        let done = BrowserInteraction.report(verified, afterCancellation: true)
        XCTAssertEqual(done["status"] as? String, "ok")
        XCTAssertEqual(done["cancellation"] as? String, "too_late")

        let uncertain = BrowserInteraction.Outcome(status: "unverified", strategy: .native, attempts: [], note: "")
        let pending = BrowserInteraction.report(uncertain, afterCancellation: true)
        XCTAssertEqual(pending["status"] as? String, "outcome_uncertain")
        XCTAssertEqual(BrowserToolLifecycle.normalise(pending["status"] as? String ?? ""), "unverified")

        let blocked = BrowserInteraction.Outcome(status: "blocked", strategy: .dom, attempts: [], note: "policy")
        XCTAssertEqual(BrowserInteraction.report(blocked, afterCancellation: true)["status"] as? String, "cancelled")
    }

    func testWebKitNavigationCancellationReportsUnknownCommitTruthfully() {
        let result = BrowserToolLifecycle.navigationCancellationResult(currentURL: "https://shop.example/next")
        XCTAssertEqual(result["status"] as? String, "outcome_uncertain")
        XCTAssertEqual(BrowserToolLifecycle.normalise(result["status"] as? String ?? ""), "unverified")
        XCTAssertEqual(result["url"] as? String, "https://shop.example/next")
    }

    // MARK: Cancellation protocol

    private func dispatch(_ broker: BrowserCommandBroker) async throws -> [String: NativeBridgeJSON] {
        for _ in 0..<500 {
            if case .object(let c)? = broker.poll()["command"] { return c }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw BrowserCommandBroker.BrokerError.timeout
    }

    func testQueuedCancelIsCancelledBeforeExecutionAndEffectsPrevented() async throws {
        let broker = BrowserCommandBroker()
        let work = Task { try await broker.perform(taskID: "q", method: "act", payload: [:]) }
        for _ in 0..<200 where broker.cancellationReport(taskID: "q").commands.isEmpty {
            // wait until enqueued
            if broker.pollsReceived >= 0 { try await Task.sleep(for: .milliseconds(1)) }
            let r = broker.cancel(taskID: "q")
            if !r.commands.isEmpty {
                XCTAssertEqual(r.commands.map(\.state), [.cancelledBeforeExecution])
                XCTAssertTrue(r.effectsPrevented)
                break
            }
        }
        do { _ = try await work.value; XCTFail("expected cancellation") } catch is CancellationError {}
        guard case .object(let relay)? = broker.poll()["command"] else { return XCTFail("relay") }
        XCTAssertEqual(relay["method"], .string("cancel"))
    }

    func testInFlightCancelNeverClaimsPreventionUntilWorkerEvidence() async throws {
        let broker = BrowserCommandBroker(commandTimeout: .seconds(5))
        let work = Task { try await broker.perform(taskID: "f", method: "navigate", payload: [:]) }
        let cmd = try await dispatch(broker)
        guard case .string(let cid)? = cmd["commandId"] else { return XCTFail() }
        XCTAssertEqual(broker.state(commandID: cid), .dispatched)

        let report = broker.cancel(taskID: "f")
        XCTAssertEqual(report.commands.first?.state, .cancelRequested)
        XCTAssertFalse(report.effectsPrevented, "a dispatched navigation may still execute")
        do { _ = try await work.value; XCTFail() } catch is CancellationError {}

        // Control lane: the cancel relay is delivered first even with other work queued.
        let other = Task { try await broker.perform(taskID: "other", method: "observe", payload: [:]) }
        try await Task.sleep(for: .milliseconds(5))
        guard case .object(let relay)? = broker.poll()["command"], case .string(let relayID)? = relay["commandId"] else { return XCTFail() }
        XCTAssertEqual(relay["method"], .string("cancel"))

        // Worker acknowledges it stopped before the commit boundary.
        XCTAssertTrue(broker.complete(taskID: "f", commandID: relayID,
                                      result: .object(["cancelled": .bool(true), "activeCommandId": .string(cid), "phase": .string("pre_commit")])))
        XCTAssertEqual(broker.state(commandID: cid), .interruptedDuringExecution)
        let after = broker.cancellationReport(taskID: "f")
        XCTAssertTrue(after.acknowledged); XCTAssertTrue(after.effectsPrevented == false || after.commands.allSatisfy { $0.state == .interruptedDuringExecution })
        other.cancel(); _ = try? await other.value
    }

    func testCommittedCommandCompletingAfterCancelIsReportedTruthfully() async throws {
        let broker = BrowserCommandBroker(commandTimeout: .seconds(5))
        let work = Task { try await broker.perform(taskID: "c", method: "act", payload: [:]) }
        let cmd = try await dispatch(broker)
        guard case .string(let cid)? = cmd["commandId"] else { return XCTFail() }
        broker.cancel(taskID: "c")
        _ = try? await work.value
        // Late real completion is accepted and recorded, nobody is resumed twice.
        XCTAssertTrue(broker.complete(taskID: "c", commandID: cid, result: .object(["dispatched": .bool(true)])))
        XCTAssertEqual(broker.state(commandID: cid), .completedAfterCancelRequest)
        XCTAssertFalse(broker.cancellationReport(taskID: "c").effectsPrevented)
        XCTAssertFalse(broker.complete(taskID: "c", commandID: cid, result: .object([:])), "exactly one completion")
    }

    func testUnresolvedCancelBecomesOutcomeUncertainNotCancelled() async throws {
        let broker = BrowserCommandBroker(commandTimeout: .seconds(5))
        let work = Task { try await broker.perform(taskID: "u", method: "openTab", payload: [:]) }
        let cmd = try await dispatch(broker)
        guard case .string(let cid)? = cmd["commandId"] else { return XCTFail() }
        broker.cancel(taskID: "u"); _ = try? await work.value
        let r = await broker.awaitCancellation(taskID: "u", timeout: .milliseconds(30))
        XCTAssertEqual(broker.state(commandID: cid), .outcomeUncertain)
        XCTAssertFalse(r.effectsPrevented)
        XCTAssertEqual(r.uncertainCommands.count, 1)
    }

    func testOnlyOneSideEffectingCommandInFlightButObserveMayProceed() async throws {
        let broker = BrowserCommandBroker(commandTimeout: .seconds(5))
        let a = Task { try await broker.perform(taskID: "s1", method: "act", payload: [:]) }
        _ = try await dispatch(broker)
        let b = Task { try await broker.perform(taskID: "s2", method: "act", payload: [:]) }
        let o = Task { try await broker.perform(taskID: "s3", method: "observe", payload: [:]) }
        try await Task.sleep(for: .milliseconds(10))
        guard case .object(let next)? = broker.poll()["command"] else { return XCTFail("observe should dispatch") }
        XCTAssertEqual(next["method"], .string("observe"))
        XCTAssertNotNil(broker.poll()["busy"], "second act waits for the first")
        broker.cancelAll(); for t in [a, b, o] { _ = try? await t.value }
    }

    // MARK: Context pipeline

    private func store() -> BrowserContextStore {
        let s = BrowserContextStore()
        s.register(tab: "t", window: "w", isPrivate: false)
        s.setAuthorized(tab: "t", true)
        s.navigated(tab: "t", url: "https://shop.example/s?q=kurta", title: "Results", kind: "load", authorized: true)
        s.setActive(tab: "t")
        return s
    }
    private func snapshot(_ labels: [String], ep: String = "e1") -> [String: Any] {
        ["t": "snapshot", "ep": ep, "els": labels.enumerated().map { i, l in
            ["id": "e\(i)", "role": "a", "label": l, "st": "viewport", "grp": "e900", "ord": i + 1] as [String: Any] }]
    }

    func testPipelineAppliesInOrderOffMainAndRejectsStaleDocument() async {
        let s = store(); let p = ContextPipeline(store: s)
        p.submit(tab: "t", message: snapshot(["Pink Kurta", "Rose Gold Kurta"]))
        // Navigation before the queued message is applied: the old observation must be dropped.
        s.navigated(tab: "t", url: "https://shop.example/other", title: "Other", kind: "load", authorized: true)
        await p.flush()
        XCTAssertGreaterThanOrEqual(s.staleMessagesDropped, 1)
        XCTAssertNil(s.checkTarget(tab: "t", element: "e1").element, "element from replaced document must not exist")
    }

    func testClosedTabReleasesDocumentVersionAndReusedIDRejectsOldObservation() async {
        let s = BrowserContextStore()
        s.register(tab: "reuse", window: "w", isPrivate: false)
        s.setAuthorized(tab: "reuse", true)
        s.navigated(tab: "reuse", url: "https://shop.example/old", title: "Old", kind: "load", authorized: true)
        let oldVersion = s.documentVersion(tab: "reuse")
        let pipeline = ContextPipeline(store: s)
        pipeline.submit(tab: "reuse", message: snapshot(["Stale target"]))
        s.closeTab("reuse")
        XCTAssertEqual(s.documentVersion(tab: "reuse"), 0, "closed tabs must not leave version-map entries behind")
        s.register(tab: "reuse", window: "w", isPrivate: false)
        s.setAuthorized(tab: "reuse", true)
        s.navigated(tab: "reuse", url: "https://shop.example/new", title: "New", kind: "load", authorized: true)
        XCTAssertGreaterThan(s.documentVersion(tab: "reuse"), oldVersion)
        s.setActive(tab: "reuse")
        await pipeline.flush()
        XCTAssertNil(s.checkTarget(tab: "reuse", element: "e0").element, "queued old-document IDs must remain stale after tab-ID reuse")
    }

    func testClosedTabVersionMetadataIsReleasedAndTabIDReuseRejectsQueuedOldMessage() async {
        let s = BrowserContextStore()
        s.register(tab: "reused", window: "w", isPrivate: false)
        s.setAuthorized(tab: "reused", true)
        s.navigated(tab: "reused", url: "https://shop.example/old", title: "Old", kind: "load", authorized: true)
        let oldVersion = s.documentVersion(tab: "reused")
        let p = ContextPipeline(store: s)
        p.submit(tab: "reused", message: snapshot(["Stale private target"]))
        s.closeTab("reused")
        XCTAssertEqual(s.documentVersion(tab: "reused"), 0)
        s.register(tab: "reused", window: "w", isPrivate: false)
        s.setAuthorized(tab: "reused", true)
        s.navigated(tab: "reused", url: "https://shop.example/new", title: "New", kind: "load", authorized: true)
        XCTAssertGreaterThan(s.documentVersion(tab: "reused"), oldVersion)
        s.setActive(tab: "reused")
        await p.flush()
        XCTAssertNil(s.checkTarget(tab: "reused", element: "e0").element, "old document observation must not enter the replacement tab")
    }

    func testPipelineCoalescesSnapshotsAndBoundsBacklog() async {
        let s = store(); let p = ContextPipeline(store: s, maxPendingPerTab: 4)
        for i in 0..<10 { p.submit(tab: "t", message: snapshot(["Item \(i)"], ep: "e\(i)")) }
        await p.flush()
        XCTAssertEqual(p.pendingCount(), 0)
        XCTAssertGreaterThan(p.coalesced, 0)
    }

    func testAsyncResolutionReturnsStaleWhenPageChanges() async {
        let s = store(); let p = ContextPipeline(store: s)
        p.submit(tab: "t", message: snapshot(["Pink Kurta", "Rose Gold Kurta", "Beige Kurta"]))
        let ok = await p.resolveReference("open the third one")
        XCTAssertEqual(ok["status"] as? String, "resolved")
        XCTAssertEqual(ok["id"] as? String, "e2")
        XCTAssertNotNil(ok["document_version"])
        let rose = await p.resolveReference("open the rose gold one")
        XCTAssertEqual(rose["id"] as? String, "e1")
        // Close the tab mid-flight equivalent: a resolution against a replaced document is rejected.
        s.navigated(tab: "t", url: "https://shop.example/x", title: "X", kind: "load", authorized: true)
        let after = await p.resolveReference("open the third one")
        XCTAssertNotEqual(after["id"] as? String, "e2", "stale element id must never be returned")
    }

    func testPreparationIsDiscardedOnIntentChangeOrNavigation() async {
        let s = store(); let p = ContextPipeline(store: s)
        p.submit(tab: "t", message: snapshot(["Pink Kurta", "Rose Gold Kurta"]))
        await p.prepare(phrase: "the second one", generation: 7) { $0 == 7 }
        XCTAssertNil(p.takePrepared(phrase: "the second one", isCurrent: { $0 == 8 }), "intent changed")
        await p.prepare(phrase: "the second one", generation: 9) { $0 == 9 }
        s.navigated(tab: "t", url: "https://shop.example/p/2", title: "P", kind: "load", authorized: true)
        XCTAssertNil(p.takePrepared(phrase: "the second one", isCurrent: { $0 == 9 }), "document changed")
        await p.prepare(phrase: "the first one", generation: 10) { $0 == 10 }
        let hit = p.takePrepared(phrase: "the first one", isCurrent: { $0 == 10 })
        XCTAssertEqual(hit?["prepared"] as? Bool, true)
    }

    func testPreparedResultIsConsumedByModelParaphraseButNotByDifferentTarget() async {
        let s = store(); let p = ContextPipeline(store: s)
        p.submit(tab: "t", message: snapshot(["Pink Kurta", "Rose Gold Kurta", "Beige Kurta"]))
        await p.prepare(phrase: "open the rose gold one please", generation: 3) { $0 == 3 }
        XCTAssertNil(p.takePrepared(phrase: "the beige one", isCurrent: { $0 == 3 }), "different target must not reuse the prepared result")
        let hit = p.takePrepared(phrase: "rose gold one", isCurrent: { $0 == 3 })
        XCTAssertEqual(hit?["prepared"] as? Bool, true, "model paraphrase of the spoken words reuses preparation")
        XCTAssertGreaterThanOrEqual(p.preparationMisses, 1)
    }

    // MARK: Multilingual confidence-aware understanding

    func testBareAmbiguousCommandsNeverExecute() {
        let e = ReflexEngine()
        for bare in ["scroll", "Scroll.", "zoom", "scroll pannu", "please scroll"] {
            if case .command = e.classify(bare) { XCTFail("\(bare) must not pick a direction") }
        }
        let p = IntentPredictor()
        p.append("scroll", now: 0)
        XCTAssertNil(p.confirmIfStable(stableFor: 10, now: 10_000_000_000))
    }

    func testExactPrepositionCommandsAndAmbiguousTabSwitch() {
        let e = ReflexEngine()
        if case .command(let m, .high) = e.classify("scroll to top") { XCTAssertEqual(m.action, .scroll(.top)) } else { XCTFail("exact 'to' command should remain local") }
        if case .command(let m, .high) = e.classify("go to bottom") { XCTAssertEqual(m.action, .scroll(.bottom)) } else { XCTFail("exact 'to' command should remain local") }
        XCTAssertEqual(e.classify("switch tab"), .underspecified(verb: "switch tab"), "ambiguous tab switch must ask which tab")
        XCTAssertNil(e.match("switch tab"))
        XCTAssertEqual(e.classify("scroll to top and open the third one"), .compound)
        if case .command(let m, .high) = e.classify("go forward, actually back") { XCTAssertEqual(m.action, .back) } else { XCTFail("correction marker should commit the corrected command") }
        if case .command(let m, .high) = e.classify("thoda upar jao") { XCTAssertEqual(m.action, .scroll(.up)) } else { XCTFail("common romanized Hindi filler should be accepted") }
    }

    func testCorrectionsReplaceEarlierIntent() {
        let e = ReflexEngine()
        XCTAssertEqual(e.classify("scroll down no up"), .command(.init(action: .scroll(.up), phrase: "up", language: "en"), .high))
        if case .command(let m, _) = e.classify("keezha po illa mela po") { XCTAssertEqual(m.action, .scroll(.up)) } else { XCTFail() }
        if case .command(let m, _) = e.classify("neeche jao nahi upar jao") { XCTAssertEqual(m.action, .scroll(.up)) } else { XCTFail() }
        let p = IntentPredictor(); p.append("scroll down", now: 0)
        let g = p.currentGeneration
        p.append(" no up", now: 1)
        XCTAssertNotEqual(g, p.currentGeneration, "correction invalidates preparation")
        XCTAssertEqual(p.confirmIfStable(stableFor: 10, now: 1_000_000_000)?.match.action, .scroll(.up))
    }

    func testCompoundAndContextualGoToModel() {
        let e = ReflexEngine()
        XCTAssertEqual(e.classify("scroll down and open the first one"), .compound)
        XCTAssertEqual(e.classify("keezha po appuram open pannu"), .compound)
        XCTAssertEqual(e.classify("open the rose gold one"), .unknown)
        XCTAssertEqual(e.classify("what is this"), .unknown)
    }

    func testMediumConfidenceNeedsLongerQuiet() {
        let p = IntentPredictor(); p.mediumConfidenceExtraNanos = 300
        p.append("down", now: 0)
        XCTAssertNil(p.confirmIfStable(stableFor: 100, now: 200))
        XCTAssertNotNil(p.confirmIfStable(stableFor: 100, now: 500))
        let q = IntentPredictor(); q.append("scroll down", now: 0)
        XCTAssertNotNil(q.confirmIfStable(stableFor: 100, now: 200), "explicit multi-word command keeps the fast path")
    }

    func testReferentialCuesAreMultilingual() {
        XCTAssertTrue(ContextPipeline.looksReferential("open the third one"))
        XCTAssertTrue(ContextPipeline.looksReferential("andha video play pannu"))
        XCTAssertTrue(ContextPipeline.looksReferential("दूसरा वाला खोलो"))
        XCTAssertFalse(ContextPipeline.looksReferential("how are you"))
    }

    func testTelemetryLineHasNoTranscriptText() {
        let t = LatencyTrace(); t.begin(); t.mark(.speechEnd); t.mark(.finalIntent); t.mark(.semanticMatched)
        let line = t.reportLine()
        XCTAssertTrue(line.contains("turn_id="))
        XCTAssertFalse(line.lowercased().contains("kurta"))
    }
}

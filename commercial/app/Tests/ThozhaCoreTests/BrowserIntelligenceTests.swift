import XCTest
@testable import ThozhaCore

/// Exercises the production observer-message → context-store → Teach Once → workflow pipeline with the exact
/// message shapes the page script emits, plus Time Machine recall and transcript parsing.
final class BrowserIntelligenceTests: XCTestCase {
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
    final class Box: @unchecked Sendable { var acts: [BrowserContextStore.UserAction] = [] }

    private func page(_ s: BrowserContextStore, tab: String = "t1", isPrivate: Bool = false, els: [[String: Any]]) {
        s.register(tab: tab, window: "w", isPrivate: isPrivate)
        s.setAuthorized(tab: tab, true); s.setActive(tab: tab)
        s.navigated(tab: tab, url: "https://shop.example/search", title: "Shop", kind: "load", authorized: true)
        s.ingest(tab: tab, message: ["ep": "a1", "t": "snapshot", "els": els])
    }
    private func el(_ id: String, _ role: String, _ label: String, sens: Bool = false) -> [String: Any] {
        ["id": id, "role": role, "label": label, "sens": sens, "vis": true]
    }

    func testUserGestureBecomesContextAndWhatDidIClick() {
        let c = Clock(); let s = BrowserContextStore(clock: { c.now })
        page(s, els: [el("e1", "button", "Add to cart"), el("e2", "a", "Reviews")])
        XCTAssertTrue(s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "click", "id": "e1"]))
        let last = s.recentUserActions().last
        XCTAssertEqual(last?.label, "Add to cart")
        let ctx = s.currentContext()
        XCTAssertTrue((ctx["last_referenced"] as? String ?? "").contains("#e1"))
        XCTAssertTrue(((ctx["recent_user_authorized_interactions"] as? [String]) ?? []).contains { $0.contains("You clicked") })
        // Unknown gesture kinds and malformed ids are rejected.
        XCTAssertFalse(s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "eval", "id": "e1"]))
    }

    func testPrivateTabGesturesAndErrorsAreNeverRecorded() {
        let s = BrowserContextStore()
        page(s, isPrivate: true, els: [el("e1", "button", "Go")])
        XCTAssertFalse(s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "click", "id": "e1"]))
        XCTAssertFalse(s.ingest(tab: "t1", message: ["t": "err", "m": "TypeError"]))
        XCTAssertTrue(s.recentUserActions().isEmpty)
        XCTAssertTrue(s.consoleErrors(tab: "t1").isEmpty)
    }

    func testConsoleErrorsCollectedBounded() {
        let s = BrowserContextStore(); page(s, els: [])
        for i in 0..<40 { _ = s.ingest(tab: "t1", message: ["t": "err", "m": "Error \(i)"]) }
        XCTAssertEqual(s.consoleErrors(tab: "t1").count, 25)
        XCTAssertEqual(s.consoleErrors(tab: "t1").last, "Error 39")
    }

    func testTeachOnceEndToEndThroughStoreCallback() {
        let s = BrowserContextStore()
        page(s, els: [el("e1", "input:search", "Search products"), el("e2", "button", "Search"), el("e3", "input:password", "Password", sens: true)])
        let session = BrowserTeachSession()
        // Not recording → gestures are ignored.
        session.gesture(.init(tab: "t1", kind: "click", element: "e2", label: "Search", role: "button", at: Date()), host: "shop.example", sensitivePage: false)
        XCTAssertTrue(session.stop().isEmpty)

        session.start()
        session.visited(url: "https://shop.example/search?q=old", sensitive: false)
        let box = Box()
        s.setOnUserAction { box.acts.append($0) }
        _ = s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "click", "id": "e1"])
        _ = s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "change", "id": "e1"])
        _ = s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "change", "id": "e3"])  // password field
        _ = s.ingest(tab: "t1", message: ["ep": "a1", "t": "uact", "k": "click", "id": "e2"])
        for a in box.acts { session.gesture(a, host: "shop.example", sensitivePage: false) }
        let steps = session.stop()
        XCTAssertEqual(steps.map { $0.kind }, [.open, .fill, .click])
        XCTAssertEqual(steps[0].label, "https://shop.example/search?q={query}", "search value becomes an input; never stored")
        XCTAssertFalse(steps.contains { $0.label.lowercased().contains("password") })

        let w = BrowserTeachSession.draft(name: "Product search", objective: "Search the shop", steps: steps)!
        XCTAssertFalse(w.approved, "drafts never run without approval")
        XCTAssertEqual(w.parameters, ["query", "search_products"])
        XCTAssertEqual(BrowserWorkflowRules.missing(w, values: ["query": "x"]), ["search_products"])
        XCTAssertTrue(BrowserWorkflowRules.missing(w, values: ["query": "x", "search_products": "laptop"]).isEmpty)
    }

    func testSensitivePageIgnored() {
        let session = BrowserTeachSession(); session.start()
        session.gesture(.init(tab: "t", kind: "click", element: "e1", label: "Continue", role: "button", at: Date()), host: "bank.example", sensitivePage: true)
        XCTAssertTrue(session.stop().isEmpty)
    }

    func testRegroundingAdaptsToLayoutAndRefusesAmbiguity() {
        let step = BrowserWorkflow.Step(kind: .click, host: "shop.example", label: "Add to cart", role: "button")
        // Layout changed: new id, same label.
        XCTAssertEqual(BrowserWorkflowRules.match(step, candidates: [("e9", "Reviews", "a"), ("e17", "Add to Cart", "button")]), "e17")
        // Wording drifted slightly.
        XCTAssertEqual(BrowserWorkflowRules.match(step, candidates: [("e4", "Add to cart now", "button"), ("e5", "Wishlist", "button")]), "e4")
        // Two identical candidates with the same role → refuse.
        XCTAssertNil(BrowserWorkflowRules.match(step, candidates: [("e1", "Add to cart", "button"), ("e2", "Add to cart", "button")]))
        // Nothing similar → refuse.
        XCTAssertNil(BrowserWorkflowRules.match(step, candidates: [("e1", "Checkout", "button")]))
    }

    func testWorkflowStorePersistsEditsAndDeletion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let st = BrowserWorkflowStore(directory: dir)
        let w = BrowserTeachSession.draft(name: "A", objective: "", steps: [.init(kind: .click, host: "x.com", label: "Go", role: "button")])!
        st.upsert(w); st.setApproved(w.id, true); st.rename(w.id, "Renamed")
        let re = BrowserWorkflowStore(directory: dir)
        XCTAssertEqual(re.all().first?.name, "Renamed")
        XCTAssertEqual(re.all().first?.approved, true)
        XCTAssertNotNil(re.find("renam"))
        re.delete(w.id)
        XCTAssertTrue(BrowserWorkflowStore(directory: dir).all().isEmpty)
    }

    func testTimeMachineRecallWithTimeWindow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cal = Calendar.current
        let yesterday = cal.startOfDay(for: now).addingTimeInterval(-3600 * 5)
        let entries: [(url: String, title: String, date: Date)] = [
            ("https://a.example/rust", "Rust ownership explained", yesterday),
            ("https://b.example/rust-old", "Rust traits", now.addingTimeInterval(-40 * 86400)),
            ("https://c.example/swift", "Swift concurrency", now.addingTimeInterval(-60)),
        ]
        let hits = BrowserTimeMachine.recall("that rust page I read yesterday", entries: entries, now: now)
        XCTAssertEqual(hits.map { $0.url }, ["https://a.example/rust"])
        XCTAssertEqual(BrowserTimeMachine.recall("rust", entries: entries, now: now).first?.url, "https://a.example/rust", "recency breaks ties")
        XCTAssertEqual(BrowserTimeMachine.retained(entries.map { $0.date }, days: 30, date: { $0 }, now: now).count, 2)
    }

    func testTranscriptParseCompactAndSeek() {
        let vtt = "WEBVTT\n\n00:00:01.000 --> 00:00:04.000\nWelcome to the course\n\n00:00:35.500 --> 00:00:39.000\n<c>Now we cover</c> gradient descent\n\n01:02:03.000 --> 01:02:05.000\nSummary"
        let cues = BrowserTranscript.parseVTT(vtt)
        XCTAssertEqual(cues.count, 3)
        XCTAssertEqual(cues[1].text, "Now we cover gradient descent")
        XCTAssertEqual(cues[2].start, 3723)
        XCTAssertEqual(BrowserTranscript.find("where they explain gradient descent", in: cues)?.start, 35.5)
        XCTAssertTrue(BrowserTranscript.compact(cues).contains("[1:02:03] Summary"))
        XCTAssertEqual(BrowserTranscript.seconds("1:05"), 65)
    }
}

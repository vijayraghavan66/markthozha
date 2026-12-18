import XCTest
@testable import ThozhaCore

final class BrowserAutonomyTests: XCTestCase {
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_000_000) }
    func act(_ kind: String, _ label: String, _ role: String = "button", tab: String = "t1") -> BrowserContextStore.UserAction {
        .init(tab: tab, kind: kind, element: "e1", label: label, role: role, at: Date())
    }

    func testMultiSiteParameterizedRecordingAndOptionalSteps() {
        let c = Clock(); let s = BrowserTeachSession(clock: { c.now })
        s.start()
        s.visited(url: "https://shop.example/search?q=laptop&page=1", sensitive: false, tab: "t1")
        s.gesture(act("click", "Accept all cookies"), host: "shop.example", sensitivePage: false)
        s.gesture(act("click", "First result"), host: "shop.example", sensitivePage: false)
        c.now += 1
        s.visited(url: "https://shop.example/item/9", sensitive: false, tab: "t1")   // caused by click → postcondition, not open
        c.now += 30
        s.visited(url: "https://reviews.example/", sensitive: false, tab: "t2")       // new tab, typed → open step
        s.gesture(act("change", "Search reviews", "input:search", tab: "t2"), host: "reviews.example", sensitivePage: false)
        let steps = s.stop()
        XCTAssertEqual(steps.map(\.kind), [.open, .click, .click, .open, .fill])
        XCTAssertEqual(steps[0].label, "https://shop.example/search?q={query}")
        XCTAssertEqual(steps[1].optional, true)
        XCTAssertNil(steps[2].optional)
        XCTAssertEqual(steps[3].newTab, true)
        let w = BrowserTeachSession.draft(name: "Compare", objective: "", steps: steps)!
        XCTAssertEqual(w.parameters, ["query", "search_reviews"])
        XCTAssertEqual(w.expectedHost, "reviews.example")
        XCTAssertFalse(w.approved)
    }

    func testURLSubstitutionRejectsInjection() {
        XCTAssertEqual(BrowserWorkflowV2.substitute("https://a.com/s?q={query}", values: ["query": "red shoes&x=1"]), "https://a.com/s?q=red%20shoes%26x%3D1")
        XCTAssertNil(BrowserWorkflowV2.substitute("https://a.com/s?q={query}", values: [:]))
        XCTAssertNil(BrowserWorkflowV2.substitute("{query}", values: ["query": "javascript:alert(1)"]))
        XCTAssertTrue(BrowserWorkflowV2.hostMatches("www.a.com", expected: "a.com"))
        XCTAssertFalse(BrowserWorkflowV2.hostMatches("evil.com", expected: "a.com"))
    }

    func testStoreEditRequiresReapprovalAndOldJSONDecodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = #"[{"id":"x","name":"Old","objective":"o","steps":[{"kind":"click","host":"a.com","label":"Go","role":"button"}],"parameters":[],"approved":true,"expectedHost":"a.com","created":0,"runs":0}]"#
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(old.utf8).write(to: dir.appendingPathComponent("browser-workflows.json"))
        let st = BrowserWorkflowStore(directory: dir)
        XCTAssertEqual(st.all().first?.steps.first?.optional, nil)
        st.editStep("x", index: 0, optional: true)
        XCTAssertEqual(st.all().first?.steps.first?.optional, true)
        XCTAssertEqual(st.all().first?.approved, false)
    }

    func testDreamSchedulerResourceGatingBackoffAndPersistence() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let s = DreamScheduler(directory: dir)
        let t0 = Date(timeIntervalSince1970: 2_000_000)
        let j = DreamJob(kind: .research, objective: "best cameras", intervalHours: DreamScheduler.interval("every day"), start: t0)
        XCTAssertEqual(j.intervalHours, 24)
        s.add(j)
        XCTAssertTrue(s.claimDue(now: t0, slots: 1, resourcesOK: false).isEmpty)
        XCTAssertEqual(s.claimDue(now: t0, slots: 1, resourcesOK: true).count, 1)
        XCTAssertTrue(s.claimDue(now: t0, slots: 1, resourcesOK: true).isEmpty, "never double-claim a running job")
        s.finish(j.id, status: "done", deliverable: nil, now: t0)   // done without a deliverable is not success
        XCTAssertEqual(s.all()[0].failures, 1)
        for _ in 0..<2 { _ = s.claimDue(now: .distantFuture, slots: 1, resourcesOK: true); s.finish(j.id, status: "failed", deliverable: nil, now: t0) }
        XCTAssertFalse(s.all()[0].enabled, "disabled after 3 failures")
        XCTAssertEqual(DreamScheduler(directory: dir).all().count, 1)
        let once = DreamJob(kind: .research, objective: "x", intervalHours: 0, start: t0); s.add(once)
        _ = s.claimDue(now: t0, slots: 5, resourcesOK: true)
        s.finish(once.id, status: "done", deliverable: "r.md", now: t0)
        XCTAssertFalse(s.find(once.id)!.enabled)
        XCTAssertEqual(s.find(once.id)!.lastDeliverable, "r.md")
    }

    func testProactiveIsQuietRateLimitedAndDismissable() {
        let p = BrowserProactive()
        var sig = BrowserSignals()
        sig.jsErrors = 5
        sig.tabTitles = ["Rust ownership guide", "Rust borrow checker", "Learning Rust traits", "Rust async book"]
        XCTAssertTrue(p.next(sig, level: .off).isEmpty)
        XCTAssertTrue(p.next(sig, level: .quiet).isEmpty, "quiet shows only important items")
        let t = Date()
        let first = p.next(sig, level: .normal, now: t)
        XCTAssertEqual(first.count, 1)
        XCTAssertNotEqual(p.next(sig, level: .normal, now: t).first?.id, first[0].id, "cooldown")
        sig.failedDownloads = ["report.pdf"]
        sig.dialogOpen = true
        XCTAssertTrue(p.next(sig, level: .quiet).isEmpty, "never during a dialog")
        sig.dialogOpen = false
        let dl = p.next(sig, level: .quiet, now: t)
        XCTAssertEqual(dl.first?.action, "downloads")
        p.dismiss(dl[0].id)
        XCTAssertTrue(p.next(sig, level: .quiet, now: t.addingTimeInterval(7200)).isEmpty)
        XCTAssertEqual(BrowserProactive.sharedTopic(sig.tabTitles), "rust")
    }

    func testContextBudget() {
        XCTAssertEqual(BrowserContextBudget.perPage(pages: 1, constrained: false), 4000)
        XCTAssertEqual(BrowserContextBudget.perPage(pages: 10, constrained: false), 1200)
        XCTAssertEqual(BrowserContextBudget.perPage(pages: 10, constrained: true), 600)
    }
}

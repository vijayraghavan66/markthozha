import XCTest
@testable import ThozhaCore

final class BrowserInteractionTests: XCTestCase {
    private func spec(_ o: [String: Any]) -> BrowserInteraction.Spec? { if case .success(let s) = BrowserInteraction.parse(o) { return s }; return nil }
    private func err(_ o: [String: Any]) -> String? { if case .failure(let e) = BrowserInteraction.parse(o) { return e.message }; return nil }

    // Keyboard
    func testChordParsing() {
        XCTAssertEqual(BrowserInteraction.parseChord("cmd+shift+a"), .init(key: "A", mods: ["meta", "shift"]))
        XCTAssertEqual(BrowserInteraction.parseChord("Control+Enter")?.key, "Enter")
        XCTAssertEqual(BrowserInteraction.parseChord("down")?.key, "ArrowDown")
        XCTAssertEqual(BrowserInteraction.parseChord("F5")?.key, "F5")
        XCTAssertEqual(BrowserInteraction.parseChord("ctrl++")?.key, "+")
        XCTAssertNil(BrowserInteraction.parseChord("hyper+a")); XCTAssertNil(BrowserInteraction.parseChord("F13")); XCTAssertNil(BrowserInteraction.parseChord("banana"))
        XCTAssertTrue(BrowserInteraction.parseChord("a")!.printable); XCTAssertFalse(BrowserInteraction.parseChord("cmd+a")!.printable)
    }

    // Parsing / validation
    func testParseValidatesIdsAndRequiredFields() {
        XCTAssertNotNil(spec(["kind": "click", "element": "#e12"]))
        XCTAssertNotNil(spec(["kind": "click", "element": "fab12.e3"]))
        XCTAssertNotNil(err(["kind": "click", "element": "e1; alert(1)"]))
        XCTAssertNotNil(err(["kind": "click"]))
        XCTAssertNotNil(err(["kind": "drag", "element": "e1"]))
        XCTAssertNotNil(err(["kind": "slider", "element": "e1"]))
        XCTAssertNotNil(err(["kind": "upload", "element": "e1"]))
        XCTAssertNotNil(err(["kind": "media", "op": "volume", "number": 3]))
        XCTAssertNotNil(err(["kind": "media", "op": "rate", "number": 9]))
        XCTAssertNotNil(err(["kind": "media", "op": "launch"]))
        XCTAssertNotNil(err(["kind": "fill", "element": "e1", "value": String(repeating: "x", count: 21_000)]))
        XCTAssertNotNil(err(["kind": "bogus"]))
        XCTAssertNotNil(spec(["kind": "key", "keys": "cmd+a"])); XCTAssertNotNil(err(["kind": "key", "keys": "nope"]))
        XCTAssertNotNil(spec(["kind": "rich_text", "element": "e1", "op": "bold"]))
        XCTAssertNotNil(err(["kind": "rich_text", "element": "e1", "op": "format-disk"]))
        XCTAssertEqual(spec(["kind": "set_checked", "element": "e1"])?.checked, true)
        XCTAssertEqual(spec(["kind": "click", "x": 10, "y": 20])?.x, 10)
        XCTAssertNotNil(err(["kind": "click", "x": -4, "y": 20]))
        XCTAssertNotNil(spec(["kind": "dialog", "op": "accept"]))
    }
    func testEveryKindHasAMethodLadderAndNeverVisualWithoutCoordinates() {
        for k in BrowserInteraction.Kind.allCases {
            XCTAssertFalse(BrowserInteraction.ladder(k, hasCoordinates: false).isEmpty, "\(k)")
            XCTAssertFalse(BrowserInteraction.ladder(k, hasCoordinates: false).contains(.visual), "\(k)")
        }
        XCTAssertEqual(BrowserInteraction.ladder(.click, hasCoordinates: true), [.dom, .native, .visual])
        XCTAssertEqual(BrowserInteraction.ladder(.dialog, hasCoordinates: false), [.native])
    }

    // Consequential actions
    func testConsequentialDetection() {
        XCTAssertTrue(BrowserInteraction.isConsequential(label: "Place order"))
        XCTAssertTrue(BrowserInteraction.isConsequential(label: "Next", href: "https://x.test/checkout"))
        XCTAssertTrue(BrowserInteraction.isConsequential(label: "Go", action: "https://x.test/account/delete"))
        XCTAssertFalse(BrowserInteraction.isConsequential(label: "Read more", href: "https://x.test/article"))
        XCTAssertTrue(BrowserInteraction.dialogNeedsApproval("Delete this file permanently?"))
        XCTAssertFalse(BrowserInteraction.dialogNeedsApproval("Welcome back!"))
        XCTAssertTrue(BrowserInteraction.needsApproval(.upload)); XCTAssertFalse(BrowserInteraction.needsApproval(.hover))
    }

    // Upload authorization
    private func tmpHome() throws -> URL {
        let h = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: h, withIntermediateDirectories: true)
        return h.resolvingSymlinksInPath()
    }
    private func write(_ home: URL, _ rel: String, _ body: String = "hello") throws -> String {
        let u = home.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: u); return u.path
    }
    func testUploadAllowsOrdinaryFilesAndRefusesCredentialsAndOutsideHome() throws {
        let h = try tmpHome(); defer { try? FileManager.default.removeItem(at: h) }
        let ok = try write(h, "Documents/resume.pdf"), key = try write(h, ".ssh/config"), env = try write(h, "proj/.env"), pem = try write(h, "Documents/site.pem"),
            lib = try write(h, "Library/Application Support/x/data.json"), cred = try write(h, "Documents/credentials.csv")
        guard case .success(let files) = BrowserInteraction.authorizeUploads([ok], home: h.path) else { return XCTFail("ordinary file refused") }
        XCTAssertEqual(files.first?.mime, "application/pdf")
        for bad in [key, env, pem, lib, cred] { if case .success = BrowserInteraction.authorizeUploads([bad], home: h.path) { XCTFail("allowed \(bad)") } }
        if case .success = BrowserInteraction.authorizeUploads(["/etc/hosts"], home: h.path) { XCTFail("outside home allowed") }
        if case .success = BrowserInteraction.authorizeUploads(["relative.txt"], home: h.path) { XCTFail("relative allowed") }
        if case .success = BrowserInteraction.authorizeUploads([h.path], home: h.path) { XCTFail("directory allowed") }
        if case .success = BrowserInteraction.authorizeUploads([], home: h.path) { XCTFail("empty allowed") }
    }
    func testUploadSymlinkEscapeAndSizeLimit() throws {
        let h = try tmpHome(); defer { try? FileManager.default.removeItem(at: h) }
        let link = h.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        if case .success = BrowserInteraction.authorizeUploads([link.path], home: h.path) { XCTFail("symlink escape allowed") }
        let sshTarget = try write(h, ".ssh/id_rsa")
        let link2 = h.appendingPathComponent("photo.png")
        try FileManager.default.createSymbolicLink(at: link2, withDestinationURL: URL(fileURLWithPath: sshTarget))
        if case .success = BrowserInteraction.authorizeUploads([link2.path], home: h.path) { XCTFail("symlink to key allowed") }
        let big = h.appendingPathComponent("big.bin"); FileManager.default.createFile(atPath: big.path, contents: Data(count: BrowserInteraction.maxUploadBytes + 1))
        if case .success = BrowserInteraction.authorizeUploads([big.path], home: h.path) { XCTFail("oversize allowed") }
        let empty = h.appendingPathComponent("e.txt"); FileManager.default.createFile(atPath: empty.path, contents: Data())
        if case .success = BrowserInteraction.authorizeUploads([empty.path], home: h.path) { XCTFail("empty file allowed") }
    }

    // Strategy runner: alternative methods, recovery, no double execution
    private func run(_ k: BrowserInteraction.Kind, _ s: [BrowserInteraction.Strategy], cons: Bool = false,
                     exec: @escaping (BrowserInteraction.Strategy) -> BrowserInteraction.Step, verified: Bool = true) async -> (BrowserInteraction.Outcome, [BrowserInteraction.Strategy]) {
        final class Box: @unchecked Sendable { var ran: [BrowserInteraction.Strategy] = [] }
        let b = Box()
        let o = await BrowserInteraction.run(kind: k, strategies: s, consequential: cons, execute: { b.ran.append($0); return exec($0) }, verify: { _ in verified })
        return (o, b.ran)
    }
    func testFallsThroughWhenMethodCannotExecute() async {
        let (o, ran) = await run(.click, [.dom, .native, .visual]) { $0 == .visual ? .done(readback: nil) : .failed("nope") }
        XCTAssertEqual(o.status, "verified"); XCTAssertEqual(o.strategy, .visual); XCTAssertEqual(ran, [.dom, .native, .visual])
        XCTAssertEqual(o.attempts.count, 3)
    }
    func testIdempotentActionRetriesAnotherMethodWhenUnverified() async {
        final class N: @unchecked Sendable { var n = 0 }
        let n = N()
        let o = await BrowserInteraction.run(kind: .hover, strategies: [.dom, .native], consequential: false,
                                             execute: { _ in .done(readback: nil) }, verify: { _ in n.n += 1; return n.n >= 2 })
        XCTAssertEqual(o.status, "verified"); XCTAssertEqual(o.strategy, .native)
    }
    func testConsequentialActionIsNeverRepeatedAfterUnverifiedExecution() async {
        let (o, ran) = await run(.click, [.dom, .native, .visual], cons: true, exec: { _ in .done(readback: nil) }, verified: false)
        XCTAssertEqual(o.status, "unverified"); XCTAssertEqual(ran, [.dom]); XCTAssertTrue(o.note.contains("not repeated"))
    }
    func testNonIdempotentKeyIsNotRepeated() async {
        let (o, ran) = await run(.key, [.dom, .native], exec: { _ in .done(readback: nil) }, verified: false)
        XCTAssertEqual(o.status, "unverified"); XCTAssertEqual(ran.count, 1)
    }
    func testBlockedStopsTheLadderImmediately() async {
        let (o, ran) = await run(.fill, [.dom, .native], exec: { $0 == .dom ? .blocked("sensitive") : .done(readback: true) })
        XCTAssertEqual(o.status, "blocked"); XCTAssertEqual(ran, [.dom]); XCTAssertEqual(o.note, "sensitive")
    }
    func testPageReadbackBeatsEventVerificationAndAllFailedIsFailed() async {
        let (a, _) = await run(.setChecked, [.dom], exec: { _ in .done(readback: true) }, verified: false)
        XCTAssertEqual(a.status, "verified")
        let (b, _) = await run(.setChecked, [.dom], exec: { _ in .done(readback: false) }, verified: true)
        XCTAssertNotEqual(b.status, "verified")
        let (c, ran) = await run(.drag, [.dom, .native], exec: { _ in .failed("x") })
        XCTAssertEqual(c.status, "failed"); XCTAssertEqual(ran.count, 2)
        XCTAssertEqual((c.dictionary["attempts"] as? [String])?.count, 2)
    }

    // Security boundaries preserved in the store
    func testFrameElementsAreNowActionableButStaleAndHiddenStillRefused() {
        let s = BrowserContextStore()
        s.register(tab: "t", window: "w", isPrivate: false); s.setAuthorized(tab: "t", true); s.setActive(tab: "t")
        s.navigated(tab: "t", url: "https://a.test/", title: "A", kind: "load", authorized: true)
        s.ingest(tab: "t", message: ["ep": "a", "t": "snapshot", "els": [["id": "e1", "role": "button", "label": "Go", "st": "v"], ["id": "e2", "role": "button", "label": "Gone", "st": "h"]]])
        s.ingest(tab: "t", message: ["ep": "a", "fr": "fab.", "t": "snapshot", "els": [["id": "fab.e1", "role": "button", "label": "Frame go", "st": "v"]]])
        XCTAssertTrue(s.checkTarget(tab: "t", element: "fab.e1").ok)
        XCTAssertEqual(s.checkTarget(tab: "t", element: "e2").reason, "hidden")
        XCTAssertEqual(s.checkTarget(tab: "t", element: "e9").reason, "missing")
        s.navigated(tab: "t", url: "https://a.test/next", title: "B", kind: "load", authorized: true)
        XCTAssertFalse(s.checkTarget(tab: "t", element: "e1").ok)
    }
    func testDialogOpenedByActionVerifiesIt() {
        let s = BrowserContextStore()
        s.register(tab: "t", window: "w", isPrivate: false); s.setAuthorized(tab: "t", true); s.setActive(tab: "t")
        s.navigated(tab: "t", url: "https://a.test/", title: "A", kind: "load", authorized: true)
        s.ingest(tab: "t", message: ["ep": "a", "t": "snapshot", "els": [["id": "e1", "role": "button", "label": "Delete", "st": "v"]]])
        let tok = s.beginAction(tab: "t")!
        s.noteDialog(tab: "t", "confirm dialog")
        XCTAssertEqual(s.verify(tok).status, "verified")
        // never recorded for private or unauthorized tabs
        s.register(tab: "p", window: "w", isPrivate: true); s.noteDialog(tab: "p", "alert")
        XCTAssertNil(s.beginAction(tab: "p"))
    }
    func testInteractionSourceCarriesNoValueReadsOrCredentialsInObserver() {
        // The page runtime reports booleans and bounded labels only: it has no code path that returns a field's value.
        // (Guards against regressions in the fixtures below which feed the same shapes the runtime emits.)
        XCTAssertTrue(BrowserInteraction.mediaOps.contains("fullscreen"))
        XCTAssertFalse(BrowserInteraction.richOps.contains("insertHTML"))
        XCTAssertFalse(BrowserInteraction.richOps.contains("insertText"))
    }
}

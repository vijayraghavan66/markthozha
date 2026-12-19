import XCTest
@testable import ThozhaCore

final class LiveToolCallTrackerTests: XCTestCase {
    /// Defect: clearing the settled set after 1024 ids re-accepted earlier calls.
    func testHandledCallIsNeverReacceptedAfterManyCalls() {
        let t = LiveToolCallTracker(historyCapacity: 4096)
        XCTAssertTrue(t.register("first")); t.finish("first")
        for i in 0..<3000 { XCTAssertTrue(t.register("c\(i)")); t.finish("c\(i)") }
        XCTAssertFalse(t.register("first"), "a handled call must not be accepted again")
    }

    /// Defect: wholesale clearing / arbitrary eviction dropped cancellation of active operations.
    func testActiveCancelledCallSurvivesHeavyChurn() {
        let t = LiveToolCallTracker(historyCapacity: 8)
        XCTAssertTrue(t.register("long-running"))
        t.cancel("long-running")
        for i in 0..<10_000 { t.register("x\(i)"); t.cancel("w\(i)"); t.finish("x\(i)") }
        XCTAssertTrue(t.isCancelled("long-running"), "an active call's cancellation must not be evicted")
        XCTAssertFalse(t.register("long-running"), "an active call must not be accepted twice")
        XCTAssertLessThanOrEqual(t.historyCount, 8)
    }

    func testBargeInCancelsOnlyCallsActiveAtThatMoment() {
        let t = LiveToolCallTracker()
        t.register("a"); t.register("b"); t.finish("b")
        t.cancelAll()
        t.register("c")
        XCTAssertTrue(t.isCancelled("a"))
        XCTAssertFalse(t.isCancelled("b"))
        XCTAssertFalse(t.isCancelled("c"))
        for i in 0..<5000 { t.register("n\(i)"); t.finish("n\(i)") }
        XCTAssertTrue(t.isCancelled("a"), "barge-in cancellation persists while the call is active")
    }

    func testWithdrawalBeforeArrivalRefusesTheCall() {
        let t = LiveToolCallTracker()
        t.cancel("early")
        XCTAssertFalse(t.register("early"))
        XCTAssertTrue(t.isCancelled("early"))
    }

    /// Defect: firstSeen grew without bound in uninterrupted sessions.
    func testMemoryIsBoundedWithoutAnyBargeIn() {
        let t = LiveToolCallTracker(historyCapacity: 256)
        for i in 0..<50_000 { t.register("id\(i)"); t.finish("id\(i)") }
        XCTAssertEqual(t.activeCount, 0)
        XCTAssertLessThanOrEqual(t.historyCount, 256)
    }
}

final class FileToolCheckToUseRaceTests: XCTestCase {
    private var root: URL!, outside: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("ft-race-\(UUID().uuidString)").resolvingSymlinksInPath()
        root = base.appendingPathComponent("root"); outside = base.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "secret".write(to: outside.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "inside".write(to: root.appendingPathComponent("sub/a.txt"), atomically: true, encoding: .utf8)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

    /// Simulates the swap that happens after `authorize` returned: the parent becomes a symlink.
    private func swapSubForSymlink() throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("sub"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("sub"), withDestinationURL: outside)
    }

    func testReadAfterSwapDoesNotEscapeRoot() throws {
        let p = FileToolPolicy(roots: [root])
        let u = try p.authorize(root.appendingPathComponent("sub/a.txt").path)
        try swapSubForSymlink()
        XCTAssertThrowsError(try AnchoredFS.read(u, root: root, limit: 1024))
    }

    func testWriteAfterSwapDoesNotEscapeRoot() throws {
        let p = FileToolPolicy(roots: [root])
        let u = try p.authorize(root.appendingPathComponent("sub/new.txt").path, forWriting: true)
        try swapSubForSymlink()
        XCTAssertThrowsError(try AnchoredFS.write(Data("x".utf8), to: u, root: root, overwrite: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("new.txt").path))
    }

    func testWriteRefusesFinalComponentSymlinkAndExistingFile() throws {
        let p = FileToolPolicy(roots: [root])
        let u = try p.authorize(root.appendingPathComponent("sub/a.txt").path, forWriting: true)
        XCTAssertThrowsError(try AnchoredFS.write(Data("y".utf8), to: u, root: root, overwrite: false), "RENAME_EXCL keeps existing file")
        try FileManager.default.removeItem(at: u)
        try FileManager.default.createSymbolicLink(at: u, withDestinationURL: outside.appendingPathComponent("a.txt"))
        XCTAssertThrowsError(try AnchoredFS.write(Data("y".utf8), to: u, root: root, overwrite: true))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("a.txt")), "secret")
    }

    func testPublicToolsStillWorkNormally() throws {
        let p = FileToolPolicy(roots: [root])
        XCTAssertEqual(p.write(path: root.appendingPathComponent("sub/b.txt").path, text: "hello", overwrite: false).status, .ok)
        XCTAssertEqual(p.read(path: root.appendingPathComponent("sub/b.txt").path).data["text"] as? String, "hello")
        XCTAssertEqual(p.makeDirectory(path: root.appendingPathComponent("sub/d").path).status, .ok)
        XCTAssertEqual(p.makeDirectory(path: root.appendingPathComponent("sub/d").path).status, .ok)
        XCTAssertNotEqual(p.write(path: root.appendingPathComponent("sub/b.txt").path, text: "again", overwrite: false).status, .ok)
    }
}

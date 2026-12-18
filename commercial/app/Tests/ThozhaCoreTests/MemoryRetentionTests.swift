import XCTest
@testable import ThozhaCore

final class MemoryRetentionTests: XCTestCase {
    func paths() -> AppPaths { AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) }

    func testRetentionPurgesOldRecordsAndPersistsAcrossLaunch() {
        let p = paths(), now = Date()
        let s = MemoryStore(paths: p)
        s.remember("I like tea", kind: .preference, topic: "drink", at: now.addingTimeInterval(-40 * 86_400))
        s.remember("Project is Thozha", kind: .fact, topic: "project", at: now)
        s.setRetention(days: 30, now: now)
        XCTAssertEqual(s.all.map(\.topic), ["project"])
        let reopened = MemoryStore(paths: p, now: now)
        XCTAssertEqual(reopened.retention.days, 30)
        XCTAssertEqual(reopened.all.count, 1)
    }

    func testSecretsAreForcedLocalOnlyAndExcludedFromContext() {
        let s = MemoryStore(paths: paths())
        let m = s.remember("my api_key=abcd1234efgh", kind: .preference, topic: "key")
        XCTAssertTrue(m.sensitive)
        XCTAssertFalse(s.contextBlock(forAgent: false, query: "key").contains("abcd1234"))
    }

    func testSearchRanksTopicAboveTextAndForgetAllClears() {
        let s = MemoryStore(paths: paths())
        s.remember("uses swift daily", kind: .fact, topic: "language")
        s.remember("prefers dark mode", kind: .preference, topic: "swift-ui")
        XCTAssertEqual(s.search("swift").first?.topic, "swift-ui")
        XCTAssertTrue(s.search("nothing-here").isEmpty)
        s.forgetAll()
        XCTAssertTrue(s.all.isEmpty)
    }
}

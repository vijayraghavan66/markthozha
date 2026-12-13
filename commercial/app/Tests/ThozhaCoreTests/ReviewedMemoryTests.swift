import Foundation
import XCTest
@testable import ThozhaCore

final class ReviewedMemoryTests: XCTestCase {
    func testAutomaticSupersedingCannotBroadenLocalOnlyMemory() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryStore(paths: AppPaths(root: root))
        let first = store.remember("Personal health note", kind: .fact, topic: "health-note", conversation: "chat-a", sensitive: true)
        let replacement = store.remember("Updated health note", kind: .fact, topic: "health-note", conversation: "chat-b", sensitive: false)
        XCTAssertTrue(replacement.sensitive)
        XCTAssertEqual(replacement.sourceConversation, "chat-b")
        XCTAssertTrue(store.contextBlock(forAgent: false).isEmpty)
        XCTAssertTrue(store.contextBlock(forAgent: true, query: "health note").isEmpty)
        XCTAssertEqual(replacement.history.first?.text, first.text)
    }

    func testReviewConflictsVisibilityHistoryAndPersistence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let store = MemoryStore(paths: paths)
        let first = try store.saveReviewed(original: nil, kind: .instruction, topic: " Reply-Style ", text: "Use short replies", localOnly: true, conversation: "fixture-chat")
        XCTAssertTrue(store.contextBlock(forAgent: false).isEmpty)
        XCTAssertTrue(store.contextBlock(forAgent: true).isEmpty)
        XCTAssertThrowsError(try store.saveReviewed(original: nil, kind: .instruction, topic: "reply-style", text: "Write long replies", localOnly: false))
        let second = try store.saveReviewed(original: first, kind: .instruction, topic: first.topic, text: "Use concise replies", localOnly: false)
        XCTAssertThrowsError(try store.removeReviewed(first, permanently: true))
        XCTAssertEqual(second.history.map(\.text), [first.text])
        XCTAssertEqual(second.sourceConversation, "fixture-chat")
        XCTAssertTrue(store.contextBlock(forAgent: true).contains(second.text))
        let reopened = MemoryStore(paths: paths)
        XCTAssertEqual(reopened.all.first?.id, first.id)
        let persisted = try XCTUnwrap(reopened.all.first)
        try reopened.removeReviewed(persisted, permanently: false)
        XCTAssertTrue(reopened.contextBlock(forAgent: false).isEmpty)
        try reopened.removeReviewed(XCTUnwrap(reopened.all.first), permanently: true)
        XCTAssertTrue(MemoryStore(paths: paths).all.isEmpty)
    }

    func testCorruptFileDoesNotAcceptUnsavedReview() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let invalid = Data("broken".utf8)
        try invalid.write(to: paths.file("memory.json"))
        let store = MemoryStore(paths: paths)
        XCTAssertThrowsError(try store.saveReviewed(original: nil, kind: .fact, topic: "fixture", text: "Uncommitted", localOnly: true))
        XCTAssertTrue(store.all.isEmpty)
        XCTAssertEqual(try Data(contentsOf: paths.file("memory.json")), invalid)
    }

    func testContextQueryOmitsUnrelatedFactsAndBoundsMemory() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryStore(paths: AppPaths(root: root))
        store.remember("The user prefers concise answers", kind: .preference, topic: "reply", sensitive: false)
        store.remember("User's private health information", kind: .fact, topic: "health", sensitive: false)
        let relevant = store.contextBlock(forAgent: false, query: "reply style")
        XCTAssertTrue(relevant.contains("concise"))
        XCTAssertFalse(relevant.contains("health information"))
        XCTAssertFalse(store.contextBlock(forAgent: false).contains("health information"))
        store.remember(String(repeating: "x", count: 4_000), kind: .fact, topic: "large-a")
        store.remember(String(repeating: "y", count: 4_000), kind: .fact, topic: "large-b")
        store.remember(String(repeating: "z", count: 4_000), kind: .fact, topic: "large-c")
        XCTAssertLessThanOrEqual(store.contextBlock(forAgent: false).count, 12_000)
    }
}

import Foundation
import Darwin
import XCTest
@testable import ThozhaCore

final class LocalAcceptanceAuthorizationTests: XCTestCase {
    func testOwnerTokenIsPrivateAndSubmissionRateIsBounded() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let auth = try LocalAcceptanceAuthorization(paths: AppPaths(root: root), maxSubmissionsPerMinute: 1)
        var info = stat()
        XCTAssertEqual(lstat(auth.fileURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
        XCTAssertTrue(auth.verify(clientID: auth.clientID, token: auth.token))
        XCTAssertFalse(auth.verify(clientID: auth.clientID, token: String(repeating: "0", count: 64)))
        let now = Date()
        XCTAssertTrue(auth.reserveSubmission(clientID: auth.clientID, token: auth.token, now: now))
        XCTAssertFalse(auth.reserveSubmission(clientID: auth.clientID, token: auth.token, now: now.addingTimeInterval(1)))
        XCTAssertTrue(auth.reserveSubmission(clientID: auth.clientID, token: auth.token, now: now.addingTimeInterval(61)))
    }

    func testAcceptanceConversationCanBeCreatedWithoutChangingCurrentConversation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let conversations = ConversationStore(paths: AppPaths(root: root))
        let current = conversations.create(title: "Existing conversation")
        let acceptance = conversations.create(title: "Thozha Browser Acceptance", select: false)
        XCTAssertEqual(conversations.currentID, current.id)
        XCTAssertNotEqual(acceptance.id, current.id)
    }
}

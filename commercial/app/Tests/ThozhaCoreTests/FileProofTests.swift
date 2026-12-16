import XCTest
@testable import ThozhaCore

final class FileProofTests: XCTestCase {
    func testExactFileRequestChecksPathAndRawContents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-proof-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("result.txt")
        let objective = "Create a new document containing exactly ‘Result: 361’, save it to \(file.path), and leave it open."
        let request = try XCTUnwrap(ExactFileProofRequest.parse(objective))

        try Data("Result: 361".utf8).write(to: file)
        XCTAssertTrue(request.verify().exactMatch)
        try Data("Result: 361\n".utf8).write(to: file)
        XCTAssertFalse(request.verify().exactMatch, "Trailing bytes must not be normalized away.")
        try Data(repeating: 0x41, count: 1_048_577).write(to: file)
        XCTAssertFalse(request.verify().pathMatches, "Oversized files must be rejected without an unbounded read.")
    }

    func testExactFileRequestRejectsSymlinksAndPathsOutsideApprovedRoots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-proof-\(UUID().uuidString)", isDirectory: true)
        let outside = URL(fileURLWithPath: "/etc/hosts")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("linked.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let linkedRequest = try XCTUnwrap(ExactFileProofRequest.parse("Save it to \(link.path) containing exactly ‘hosts’"))
        XCTAssertFalse(linkedRequest.verify().pathMatches)

        let external = ExactFileProofRequest(path: outside.path, expectedText: "")
        XCTAssertFalse(external.verify().pathMatches)
    }
}

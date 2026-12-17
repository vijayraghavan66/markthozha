import XCTest
@testable import ThozhaCore

final class FileProofTests: XCTestCase {
    func testExactFileRequestResolvesGeneralDestinationForms() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cases: [(String, String)] = [
            ("Save it to ~/Documents/acceptance.txt containing exactly ‘Result: 361’", home.appendingPathComponent("Documents/acceptance.txt").path),
            ("Save it to \"$HOME/Downloads/Research Notes.txt\" containing exactly ‘finding’", home.appendingPathComponent("Downloads/Research Notes.txt").path),
            ("Save it to Documents/summary.md containing exactly ‘summary’", home.appendingPathComponent("Documents/summary.md").path),
            ("Save it to Reports/summary.md containing exactly ‘summary’", home.appendingPathComponent("Reports/summary.md").path),
            ("Save it to summary.md containing exactly ‘summary’", home.appendingPathComponent("summary.md").path),
            ("Save the document in my Documents folder as ‘report.txt’ containing exactly ‘report’", home.appendingPathComponent("Documents/report.txt").path),
            ("Save it to \"\(home.appendingPathComponent("Documents/notes with spaces.txt").path)\" containing exactly ‘notes’", home.appendingPathComponent("Documents/notes with spaces.txt").path),
            ("Save it to /tmp/thozha-proof.txt containing exactly ‘temporary’", "/private/tmp/thozha-proof.txt")
        ]
        for (objective, expectedPath) in cases {
            let request = try XCTUnwrap(ExactFileProofRequest.parse(objective), objective)
            XCTAssertEqual(request.path, expectedPath, objective)
        }
    }

    func testExactFileRequestDoesNotGuessAmbiguousOrUnsafePaths() throws {
        for objective in [
            "Save it to ~/Documents/my report.txt containing exactly ‘text’",
            "Save it to ~/../outside/report.txt containing exactly ‘text’",
            "Save it to /etc/hosts containing exactly ‘text’",
            "Save the notes in Documents containing exactly ‘text’"
        ] {
            let unresolved = try XCTUnwrap(ExactFileProofRequest.parse(objective), objective)
            XCTAssertTrue(unresolved.path.isEmpty, "Unresolved destinations must stop before planning or mutation: \(objective)")
            XCTAssertEqual(unresolved.expectedText, "text")
        }
        XCTAssertNil(ExactFileProofRequest.parse("Create a note containing exactly ‘text’"),
                     "An exact-content request without a save objective must not be treated as a file save.")
    }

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

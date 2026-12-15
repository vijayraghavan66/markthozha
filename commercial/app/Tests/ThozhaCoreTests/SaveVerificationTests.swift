import XCTest
import AppKit
@testable import ThozhaCore
@testable import ThozhaAX

/// Regression coverage for native typing and save verification. These tests exercise the
/// pure verification helpers; the signed-app AX path is covered by the disposable fixtures.
final class SaveVerificationTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-save-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ contents: String) throws -> String {
        let url = root.appendingPathComponent(name)
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    // MARK: exact user text

    func testExactTextPreservesLeadingTrailingWhitespace() {
        let args = AgentToolArguments(["text": " works \n"])
        XCTAssertEqual(args.string("text"), "works")
        XCTAssertEqual(ComputerToolService.exactText(args, "text"), " works \n")
    }

    func testExactTextFallsBackForNonStringValues() {
        let args = AgentToolArguments(["text": 42])
        XCTAssertEqual(ComputerToolService.exactText(args, "text"), "42")
    }

    // MARK: plain text comparison

    func testPlainTextMatchesExactlyExceptTrailingNewline() throws {
        let path = try write("doc.txt", "Thozha computer tool works\n")
        XCTAssertEqual(ComputerToolService.savedTextMatches(path: path, expected: "Thozha computer tool works"), true)
        XCTAssertEqual(ComputerToolService.savedTextMatches(path: path, expected: "Thozha computer tool works\n"), true)
    }

    func testPlainTextRejectsLostLeadingWhitespace() throws {
        let path = try write("doc.txt", "works\n")
        XCTAssertEqual(ComputerToolService.savedTextMatches(path: path, expected: " works"), false)
    }

    func testPlainTextRejectsTruncatedOrChangedContent() throws {
        let path = try write("doc.txt", "Thozha computer tool")
        XCTAssertEqual(ComputerToolService.savedTextMatches(path: path, expected: "Thozha computer tool works"), false)
    }

    func testPlainTextRejectsInvalidUTF8() throws {
        let url = root.appendingPathComponent("bad.txt")
        try Data([0xFF, 0xFE, 0x00, 0x41]).write(to: url)
        XCTAssertEqual(ComputerToolService.savedTextMatches(path: url.path, expected: "A"), false)
    }

    func testContentComparisonIsSkippedForUnknownFormat() throws {
        let path = try write("doc.bin", "anything")
        XCTAssertNil(ComputerToolService.savedTextMatches(path: path, expected: "anything"))
    }

    // MARK: truthful format handling

    func testPlainTextSaveResultReportsContentVerified() throws {
        let path = try write("doc.md", "line one\nline two")
        let result = ComputerToolService.diskSaveResult(path: path, expected: "line one\nline two", app: "TextEdit")
        XCTAssertEqual(result.status, .ok)
        XCTAssertTrue(result.verified)
        XCTAssertEqual(result.data["content_verified"] as? Bool, true)
    }

    func testMismatchedSaveResultIsUnverified() throws {
        let path = try write("doc.md", "something else")
        let result = ComputerToolService.diskSaveResult(path: path, expected: "expected text", app: "TextEdit")
        XCTAssertEqual(result.status, .unverified)
        XCTAssertFalse(result.verified)
        XCTAssertEqual(result.data["content_verified"] as? Bool, false)
    }

    func testRichTextSaveResultComparesExtractedText() throws {
        let expected = "Rich text body"
        let attributed = NSAttributedString(string: expected)
        let rtf = try attributed.data(from: NSRange(location: 0, length: attributed.length),
                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        let url = root.appendingPathComponent("doc.rtf")
        try rtf.write(to: url)

        let matched = ComputerToolService.diskSaveResult(path: url.path, expected: expected, app: "TextEdit")
        XCTAssertEqual(matched.status, .ok)
        XCTAssertEqual(matched.data["content_verified"] as? Bool, true)

        let mismatched = ComputerToolService.diskSaveResult(path: url.path, expected: "different body", app: "TextEdit")
        XCTAssertEqual(mismatched.status, .unverified)
        XCTAssertEqual(mismatched.data["content_verified"] as? Bool, false)
    }

    func testUnsupportedFormatIsReportedAsWrittenButNotCompared() throws {
        let url = root.appendingPathComponent("doc.pdf")
        try Data("%PDF-1.4".utf8).write(to: url)
        let result = ComputerToolService.diskSaveResult(path: url.path, expected: "document body", app: "Preview")
        XCTAssertEqual(result.status, .ok)
        XCTAssertTrue(result.verified)
        XCTAssertEqual(result.data["content_verified"] as? Bool, false)
        XCTAssertTrue(result.summary.contains("not compared"))
    }

    func testUnavailableBodyReportsNoContentComparison() throws {
        let path = try write("doc.txt", "whatever")
        let result = ComputerToolService.diskSaveResult(path: path, expected: nil, app: "TextEdit")
        XCTAssertEqual(result.status, .ok)
        XCTAssertEqual(result.data["content_verified"] as? Bool, false)
        XCTAssertTrue(result.summary.contains("not compared"))
    }

    func testNoObservedWriteIsUnverified() {
        let result = ComputerToolService.saveTimeoutResult(path: "/tmp/doc.txt", app: "TextEdit")
        XCTAssertEqual(result.status, .unverified)
        XCTAssertFalse(result.verified)
        XCTAssertTrue(result.summary.contains("not verified"))
    }

    func testAlreadySavedContentVerifiesWithoutClaimingAWrite() throws {
        let path = try write("doc.txt", "already on disk\n")
        let result = try XCTUnwrap(ComputerToolService.alreadySavedResult(path: path, expected: "already on disk", app: "TextEdit"))
        XCTAssertEqual(result.status, .ok)
        XCTAssertTrue(result.verified)
        XCTAssertEqual(result.data["content_verified"] as? Bool, true)
        XCTAssertEqual(result.data["write_observed"] as? Bool, false)
        XCTAssertTrue(result.summary.contains("no new write"))
    }

    func testAlreadySavedResultRejectsMismatchAndMissingBody() throws {
        let path = try write("doc.txt", "different\n")
        XCTAssertNil(ComputerToolService.alreadySavedResult(path: path, expected: "expected", app: "TextEdit"))
        XCTAssertNil(ComputerToolService.alreadySavedResult(path: path, expected: nil, app: "TextEdit"))
        XCTAssertNil(ComputerToolService.alreadySavedResult(path: path, expected: "", app: "TextEdit"))
    }

    // MARK: document targeting

    func testDocumentTextUsesTheUniqueTextAreaNotTheLongestValue() {
        let obs = Observation(app: "TextEdit", window: "notes.txt", elements: [
            UIElement(id: "1", role: "textfield", label: "search", frame: [0, 0, 10, 10], value: "a much longer unrelated search value"),
            UIElement(id: "2", role: "textarea", label: "Document", frame: [0, 0, 100, 100], value: "body"),
        ])
        XCTAssertEqual(ComputerToolService.documentText(obs), "body")
    }

    func testDocumentTextRequiresTargetWhenMultipleTextAreasExist() {
        let obs = Observation(app: "Editor", window: "split", elements: [
            UIElement(id: "1", role: "textarea", label: "left", value: "one"),
            UIElement(id: "2", role: "textarea", label: "right", value: "two"),
        ])
        XCTAssertNil(ComputerToolService.documentText(obs))
        XCTAssertEqual(ComputerToolService.documentText(obs, target: obs.elements[1]), "two")
    }

    func testDocumentTextIgnoresSecureFieldsAndEmptyValues() {
        let obs = Observation(app: "App", window: "w", elements: [
            UIElement(id: "1", role: "textfield", label: "password", value: ""),
        ])
        XCTAssertNil(ComputerToolService.documentText(obs))
    }

    // MARK: verification must require a real transition

    func testTypeVerificationRejectsTextThatWasAlreadyPresent() {
        let before = Observation(app: "Notes", window: "w", elements: [
            UIElement(id: "1", role: "textarea", label: "Body", value: "Hello"),
        ])
        let unchanged = Observation(app: "Notes", window: "w", elements: [
            UIElement(id: "1", role: "textarea", label: "Body", value: "Hello"),
        ])
        let changed = Observation(app: "Notes", window: "w", elements: [
            UIElement(id: "1", role: "textarea", label: "Body", value: "Hello world"),
        ])
        XCTAssertFalse(ComputerToolService.typeTransitionVerified(before: before, after: unchanged,
                                                                   target: before.elements[0],
                                                                   focusBefore: nil, focusAfter: nil, text: "Hello"))
        XCTAssertTrue(ComputerToolService.typeTransitionVerified(before: before, after: changed,
                                                                  target: before.elements[0],
                                                                  focusBefore: nil, focusAfter: nil, text: "Hello"))
    }

    func testTypeVerificationRequiresUnicodeAndMultilineContent() {
        let before = Observation(app: "Editor", window: "w", elements: [
            UIElement(id: "1", role: "textarea", label: "Body", value: ""),
        ])
        let expected = "தமிழ் வணக்கம்\nsecond line"
        let after = Observation(app: "Editor", window: "w", elements: [
            UIElement(id: "1", role: "textarea", label: "Body", value: expected),
        ])
        XCTAssertTrue(ComputerToolService.typeTransitionVerified(before: before, after: after,
                                                                  target: before.elements[0],
                                                                  focusBefore: nil, focusAfter: nil, text: expected))
    }

    // MARK: verification scope

    func testVerificationRefusesCredentialDirectories() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertFalse(ComputerToolService.isAuthorizedDocumentPath(home.appendingPathComponent("Library/Keychains/login.keychain-db")))
        XCTAssertFalse(ComputerToolService.isAuthorizedDocumentPath(home.appendingPathComponent(".ssh/id_ed25519")))
        XCTAssertFalse(ComputerToolService.isAuthorizedDocumentPath(URL(fileURLWithPath: "/etc/hosts")))
    }

    func testVerificationAllowsOrdinaryDocumentPaths() {
        XCTAssertTrue(ComputerToolService.isAuthorizedDocumentPath(root.appendingPathComponent("doc.txt")))
        XCTAssertTrue(ComputerToolService.isAuthorizedDocumentPath(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/notes.txt")))
    }

    func testVerificationRefusesSymlinkedDocuments() throws {
        let real = root.appendingPathComponent("real.txt")
        try "secret".write(to: real, atomically: true, encoding: .utf8)
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertNil(ComputerToolService.readableDocumentText(atPath: link.path))
    }
}

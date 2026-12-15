import XCTest
@testable import ThozhaCore

final class SetupAutoVerificationTests: XCTestCase {
    let safe: [SetupCheckID] = [.accessibility, .automation, .screenRecording, .codingAgent, .browserCompanion]

    func c(_ id: SetupCheckID, _ s: SetupCheckState, _ action: String?) -> SetupCheck {
        SetupCheck(id: id, capability: .computerControl, state: s, detail: "", actionTitle: action)
    }

    func testRunsFunctionalTestsInOrder() {
        let checks = [c(.accessibility, .actionRequired, "Test Accessibility"), c(.automation, .actionRequired, "Test automation")]
        XCTAssertEqual(SetupAutoVerification.next(checks: checks, attempted: [], safe: safe), .accessibility)
        XCTAssertEqual(SetupAutoVerification.next(checks: checks, attempted: [.accessibility], safe: safe), .automation)
        XCTAssertNil(SetupAutoVerification.next(checks: checks, attempted: [.accessibility, .automation], safe: safe))
    }

    func testNeverAutoRequestsPermissionsPairingOrKeys() {
        for title in ["Allow", "Open System Settings", "Pair", "Add key", "Choose", "Confirm Free tier", "Play tone"] {
            XCTAssertFalse(SetupAutoVerification.isRunnable(c(.automation, .actionRequired, title)), title)
        }
    }

    func testNeverRerunsVerifiedOrFailedOrUnsafeChecks() {
        let checks = [c(.accessibility, .verified, nil), c(.automation, .failed, "Retry Automation test"),
                      c(.microphone, .actionRequired, "Test microphone"), c(.geminiLive, .actionRequired, "Test Live voice")]
        XCTAssertNil(SetupAutoVerification.next(checks: checks, attempted: [], safe: safe))
    }

    func testCannotFinishWhileAnyEnabledCheckUnverified() {
        let checks = [c(.accessibility, .verified, nil), c(.automation, .actionRequired, "Test automation")]
        XCTAssertFalse(SetupReadiness.canFinish(enabled: [.computerControl], checks: checks))
        XCTAssertTrue(SetupReadiness.canFinish(enabled: [.computerControl],
                                               checks: [c(.accessibility, .verified, nil), c(.automation, .verified, nil)]))
    }

    /// Regression for the 2026-12-15 crash: every manually created AppKit window
    /// in the Preview target must opt out of release-on-close, or close() plus
    /// ARC double-releases it (-[NSWindow release]: message sent to deallocated instance).
    func testManualWindowsOptOutOfReleaseWhenClosed() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/ThozhaPreview").standardized
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (i, line) in lines.enumerated() where line.contains("NSWindow(contentRect") || line.contains("NSPanel(contentRect") {
                let window = lines[i..<min(lines.count, i + 8)].joined(separator: "\n")
                XCTAssertTrue(window.contains("isReleasedWhenClosed = false"),
                              "\(file.lastPathComponent):\(i + 1) creates a window without isReleasedWhenClosed = false")
            }
        }
    }
}

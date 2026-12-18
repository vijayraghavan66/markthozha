import XCTest
@testable import ThozhaCore

final class SetupScanTests: XCTestCase {
    let caps = SetupCapability.recommended

    func testFreshMacSkipsNothing() {
        let s = SetupScan.satisfied(SetupEnvironment(), capabilities: caps)
        XCTAssertTrue(s.isEmpty)
        XCTAssertEqual(SetupScan.next(after: .personalize, skipping: false, satisfied: s), .voice)
    }

    func testKeyPresentButUnverifiedIsNotSatisfied() {
        var e = SetupEnvironment(); e.geminiKeyPresent = true
        XCTAssertFalse(SetupScan.satisfied(e, capabilities: caps).contains(.conversation))
        XCTAssertFalse(SetupScan.items(e, capabilities: caps).first { $0.id == "gemini" }!.ready)
    }

    func testVerifiedStateSkipsStagesButNeverChecks() {
        var e = SetupEnvironment()
        e.geminiVerified = true; e.reasoningReady = true
        e.accessibilityGranted = true; e.automationGranted = true; e.microphoneGranted = true
        let s = SetupScan.satisfied(e, capabilities: caps)
        XCTAssertEqual(SetupScan.next(after: .voice, skipping: false, satisfied: s, extraSkip: { $0 == .pointer }), .checks)
        XCTAssertEqual(SetupScan.next(after: .checks, skipping: false, satisfied: Set(SetupStage.allCases)), .done)
    }

    func testPermissionsRequiredOnlyForSelectedCapabilities() {
        var e = SetupEnvironment(); e.accessibilityGranted = true; e.automationGranted = true
        XCTAssertFalse(SetupScan.satisfied(e, capabilities: caps).contains(.permissions))     // voice needs mic
        XCTAssertTrue(SetupScan.satisfied(e, capabilities: [.conversation, .computerControl]).contains(.permissions))
        let mic = SetupScan.items(e, capabilities: [.conversation]).first { $0.id == "microphone" }!
        XCTAssertEqual(mic.kind, .optional)
    }

    func testResumable() {
        var s = SetupState(); XCTAssertFalse(SetupScan.isResumable(s))
        s.stage = .permissions; XCTAssertTrue(SetupScan.isResumable(s))
        s.completed = true; XCTAssertFalse(SetupScan.isResumable(s))
    }
}

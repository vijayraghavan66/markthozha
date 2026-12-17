import XCTest
@testable import ThozhaCore

final class VoiceRecoveryPlanTests: XCTestCase {
    func testMicrophonePermissionNeverAutoRetries() {
        let p = VoiceRecoveryPlan.plan(error: "Microphone permission denied", status: "unavailable", attempt: 0)
        XCTAssertEqual(p.action, .openMicrophoneSettings); XCTAssertFalse(p.autoRetry)
    }
    func testNetworkRetriesAreBoundedWithBackoff() {
        let a = VoiceRecoveryPlan.plan(error: "network connection lost", status: "reconnecting", attempt: 1)
        XCTAssertTrue(a.autoRetry); XCTAssertEqual(a.retryDelay, 2)
        let b = VoiceRecoveryPlan.plan(error: "network connection lost", status: "reconnecting", attempt: 3)
        XCTAssertFalse(b.autoRetry); XCTAssertEqual(b.action, .checkNetwork)
    }
    func testQuotaSuggestsProviderSwitch() {
        XCTAssertEqual(VoiceRecoveryPlan.plan(error: "429 quota", status: "", attempt: 0).action, .switchProvider)
    }
    func testNoErrorNoAction() {
        XCTAssertEqual(VoiceRecoveryPlan.plan(error: nil, status: "listening", attempt: 0).action, VoiceRecoveryAction.none)
    }
    func testProgressIsHonest() {
        var p = VoiceTaskProgress(taskID: "t", title: "x", stepsDone: 2)
        XCTAssertNil(p.fraction); XCTAssertEqual(p.summary, "2 steps done")
        p.stepsPlanned = 4; XCTAssertEqual(p.fraction, 0.5); XCTAssertEqual(p.summary, "Step 3 of 4")
        p.paused = true; XCTAssertEqual(p.controls, ["resume", "stop"])
        p.needsApproval = true; XCTAssertEqual(p.controls, ["approve", "deny", "stop"])
    }
}

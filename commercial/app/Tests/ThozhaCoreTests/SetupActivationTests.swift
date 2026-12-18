import XCTest
@testable import ThozhaCore

final class SetupActivationTests: XCTestCase {
    func testReadinessCountsOnlyRequiredItems() {
        var e = SetupEnvironment(); e.hasOutputDevice = true
        let r = SetupScan.readiness(SetupScan.items(e, capabilities: [.conversation]))
        XCTAssertEqual(r.requiredTotal, 1)      // Gemini only; mic/speaker/AX optional
        XCTAssertEqual(r.requiredReady, 0)
        XCTAssertFalse(r.allRequiredReady)
        XCTAssertEqual(r.fraction, 0)
    }
    func testOfflineMakesCloudOptionalAndSkipsCloudStages() {
        let items = SetupScan.items(SetupEnvironment(), capabilities: [.conversation], mode: .offline)
        XCTAssertEqual(items.first { $0.id == "gemini" }?.kind, .optional)
        XCTAssertEqual(SetupScan.notApplicable(mode: .offline), [.conversation, .reasoning, .authentication])
        XCTAssertTrue(SetupScan.notApplicable(mode: .cloud).isEmpty)
        let next = SetupScan.next(after: .voice, skipping: false, satisfied: []) {
            SetupScan.notApplicable(mode: .offline).contains($0)
        }
        XCTAssertEqual(next, .permissions)
    }
    func testActivationNeverClaimsUnverifiedOnline() {
        var e = SetupEnvironment(); e.geminiKeyPresent = true   // key alone is not verification
        let lines = SetupScan.activationLines(e, capabilities: [.conversation, .voice, .computerControl], mode: .cloud)
        XCTAssertTrue(lines.allSatisfy { !$0.online })
        e.geminiVerified = true; e.accessibilityGranted = true
        let l2 = SetupScan.activationLines(e, capabilities: [.conversation, .computerControl], mode: .cloud)
        XCTAssertTrue(l2.allSatisfy(\.online))
    }
}

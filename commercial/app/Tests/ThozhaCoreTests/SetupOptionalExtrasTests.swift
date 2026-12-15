import XCTest
@testable import ThozhaCore

final class SetupOptionalExtrasTests: XCTestCase {
    private func c(_ id: SetupCheckID, _ cap: SetupCapability, _ s: SetupCheckState) -> SetupCheck {
        SetupCheck(id: id, capability: cap, state: s, detail: "")
    }

    func testBrowserAndCodingAreOptional() {
        XCTAssertTrue(SetupCapability.browserIntegration.isOptional)
        XCTAssertTrue(SetupCapability.codingAgent.isOptional)
        XCTAssertFalse(SetupCapability.voice.isOptional)
        XCTAssertFalse(SetupCapability.computerControl.isOptional)
        XCTAssertFalse(SetupCapability.visualHelp.isOptional)
    }

    func testFailedOrDisconnectedOptionalExtrasNeverBlockFinish() {
        let enabled: Set<SetupCapability> = [.computerControl, .browserIntegration, .codingAgent]
        let checks = [c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .verified),
                      c(.browserCompanion, .browserIntegration, .failed), c(.codingAgent, .codingAgent, .actionRequired)]
        XCTAssertTrue(SetupReadiness.canFinish(enabled: enabled, checks: checks))
    }

    func testRequiredChecksStayEnforcedAlongsideOptional() {
        let enabled: Set<SetupCapability> = [.computerControl, .browserIntegration]
        let checks = [c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .actionRequired),
                      c(.browserCompanion, .browserIntegration, .verified)]
        XCTAssertFalse(SetupReadiness.canFinish(enabled: enabled, checks: checks))
    }

    func testOnlyOptionalEnabledCannotFinish() {
        XCTAssertFalse(SetupReadiness.canFinish(enabled: [.browserIntegration],
                                                checks: [c(.browserCompanion, .browserIntegration, .verified)]))
    }
}

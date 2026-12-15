import XCTest
@testable import ThozhaCore

final class RepairSetupTests: XCTestCase {
    func tmp() -> AppPaths { AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("repair-\(UUID().uuidString)")) }

    func testRepairReopensAtStagePreservingPreferences() {
        let s = SetupStore(paths: tmp())
        s.update { $0.completed = true; $0.stage = .done; $0.userName = "V"; $0.voice = "Kore"; $0.primary = .init(vendor: .openai, method: .cli) }
        s.reopen(at: .permissions)
        XCTAssertFalse(s.state.completed)
        XCTAssertEqual(s.state.stage, .permissions)
        XCTAssertEqual(s.state.userName, "V"); XCTAssertEqual(s.state.voice, "Kore")
        XCTAssertEqual(s.state.primary, .init(vendor: .openai, method: .cli))
    }

    func testOutstandingListsOnlyUnverifiedEnabledChecks() {
        let checks = [SetupCheck(id: .accessibility, capability: .computerControl, state: .verified, detail: ""),
                      SetupCheck(id: .automation, capability: .computerControl, state: .actionRequired, detail: "")]
        XCTAssertEqual(SetupReadiness.outstanding(enabled: [.computerControl], checks: checks), [.automation])
        XCTAssertEqual(SetupReadiness.outstanding(enabled: [.visualHelp], checks: checks), [.screenRecording])
        XCTAssertFalse(SetupReadiness.canFinish(enabled: [.computerControl], checks: checks))
    }

    func testSkippingCapabilityRemovesItFromRequirements() {
        let enabled = SetupReadiness.enabling(.voice, false, in: [.voice, .computerControl])
        XCTAssertEqual(enabled, [.computerControl])
        XCTAssertEqual(SetupReadiness.enabling(.voice, true, in: enabled), [.voice, .computerControl])
    }
}

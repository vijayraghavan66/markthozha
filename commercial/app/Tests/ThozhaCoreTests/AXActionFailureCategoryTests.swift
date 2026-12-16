import XCTest
@testable import ThozhaCore

final class AXActionFailureCategoryTests: XCTestCase {
    func testAccessibilityDispatchFailuresKeepSafeSpecificCategories() {
        XCTAssertEqual(ObjectiveEngine.actionFailureCategory(
            NSError(domain: "com.thozha.ax.action", code: 2)), "ax_activation_timeout")
        XCTAssertEqual(ObjectiveEngine.actionFailureCategory(
            NSError(domain: "com.thozha.ax.action", code: 5)), "ax_target_changed")
        XCTAssertEqual(ObjectiveEngine.actionFailureCategory(
            NSError(domain: "com.thozha.ax.action", code: 7)), "ax_action_rejected")
    }
}

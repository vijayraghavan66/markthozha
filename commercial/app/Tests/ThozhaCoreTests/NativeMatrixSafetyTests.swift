import XCTest
@testable import ThozhaAX

final class NativeMatrixSafetyTests: XCTestCase {
    func testStickiesPersistenceProbeRequiresExplicitDisposableProfileOptIn() {
        XCTAssertFalse(NativeMatrixSafety.includesStickiesPersistenceProbe(environment: [:]))
        XCTAssertFalse(NativeMatrixSafety.includesStickiesPersistenceProbe(environment: ["THOZHA_NATIVE_MATRIX_STICKIES": "0"]))
        XCTAssertTrue(NativeMatrixSafety.includesStickiesPersistenceProbe(environment: ["THOZHA_NATIVE_MATRIX_STICKIES": "1"]))
    }
}

import XCTest
@testable import ThozhaCore

final class CLIRunnerTests: XCTestCase {
    func testCapturesBothOutputStreams() async {
        let result = await CLIRunner.run("/bin/sh", ["-c", "printf 'fixture-out'; printf 'fixture-err' >&2"], timeout: 3)
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.out, "fixture-out")
        XCTAssertEqual(result.err, "fixture-err")
    }

    func testTimeoutTerminatesTheOwnedChildProcess() async {
        let result = await CLIRunner.run("/bin/sleep", ["5"], timeout: 0.05)
        XCTAssertNotEqual(result.code, 0)
    }
}

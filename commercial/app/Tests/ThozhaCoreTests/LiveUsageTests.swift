import XCTest
@testable import ThozhaCore

final class LiveUsageTests: XCTestCase {
    private func root() -> AppPaths {
        AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thozha-live-usage-\(UUID().uuidString)"))
    }

    func testUsageMetadataIsParsedInsteadOfDiscarded() throws {
        var resume: String?
        let events = LiveSession.parse(Data(#"{"usageMetadata":{"promptTokenCount":120,"responseTokenCount":45,"totalTokenCount":165,"thoughtsTokenCount":5}}"#.utf8), resume: &resume)
        guard case .usage(let usage) = try XCTUnwrap(events.first) else { return XCTFail("usage event missing") }
        XCTAssertEqual(usage.promptTokens, 120)
        XCTAssertEqual(usage.responseTokens, 45)
        XCTAssertEqual(usage.totalTokens, 165)
        XCTAssertEqual(usage.thoughtTokens, 5)
    }

    func testUsageFallsBackToCandidatesAndThoughtsWhenResponseCountIsAbsent() throws {
        var resume: String?
        let events = LiveSession.parse(Data(#"{"usageMetadata":{"promptTokenCount":9,"candidatesTokenCount":7,"thoughtsTokenCount":3}}"#.utf8), resume: &resume)
        guard case .usage(let usage) = try XCTUnwrap(events.first) else { return XCTFail("usage event missing") }
        XCTAssertEqual(usage.responseTokens, 10)
        XCTAssertEqual(usage.totalTokens, 19)
    }

    func testAccumulatorHandlesCumulativeAndPerTurnCountersWithoutDoubleCounting() {
        var accumulator = LiveUsageAccumulator()
        XCTAssertEqual(accumulator.consume(.init(promptTokens: 100, responseTokens: 20))?.tokensIn, 100)
        XCTAssertEqual(accumulator.consume(.init(promptTokens: 150, responseTokens: 30))?.tokensIn, 50)
        XCTAssertEqual(accumulator.measuredIn, 150)
        XCTAssertEqual(accumulator.measuredOut, 30)
        // A new turn resets the provider's counters; record that turn in full.
        XCTAssertEqual(accumulator.consume(.init(promptTokens: 10, responseTokens: 5))?.tokensOut, 5)
        XCTAssertEqual(accumulator.measuredIn, 160)
        XCTAssertEqual(accumulator.measuredOut, 35)
        XCTAssertNil(accumulator.consume(.init(promptTokens: 0, responseTokens: 0)))
    }

    func testLiveUsageIsMeasuredAndNeverZero() {
        let ledger = UsageLedger(paths: root())
        ledger.recordLiveMeasured(tokensIn: 120, tokensOut: 45)
        let month = ledger.current()
        XCTAssertEqual(month.calls, 1)
        XCTAssertEqual(month.tokensIn, 120)
        XCTAssertEqual(month.tokensOut, 45)
        XCTAssertEqual(month.measured, 1)
        XCTAssertEqual(month.estimated, 0)
        XCTAssertEqual(month.live, 1)
    }

    func testEstimateIsClearlySeparatedFromMeasuredUsage() {
        let ledger = UsageLedger(paths: root())
        ledger.recordLiveEstimated(tokensIn: 80, tokensOut: 20)
        let month = ledger.current()
        XCTAssertEqual(month.calls, 1)
        XCTAssertEqual(month.measured, 0)
        XCTAssertEqual(month.estimated, 1)
        XCTAssertEqual(month.live, 1)
        XCTAssertGreaterThan(month.tokensIn + month.tokensOut, 0)
    }

    func testLegacyLedgerDecodesAndCountsAsMeasured() throws {
        let paths = root()
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let legacy = #"{"limitUSD":10,"months":[{"key":"2026-12","tokensIn":100,"tokensOut":50,"calls":2}]}"#
        try Data(legacy.utf8).write(to: paths.file("usage.json"))
        let ledger = UsageLedger(paths: paths)
        let month = ledger.current(at: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!)
        XCTAssertEqual(month.calls, 2)
        XCTAssertEqual(month.measured, 2)
        XCTAssertEqual(month.estimated, 0)
        ledger.recordLiveEstimated(tokensIn: 40, tokensOut: 10, at: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!)
        let after = ledger.current(at: ISO8601DateFormatter().date(from: "2026-12-15T00:00:00Z")!)
        XCTAssertEqual(after.measured, 2)
        XCTAssertEqual(after.estimated, 1)
        XCTAssertEqual(after.calls, 3)
    }

    func testEstimateUsesAudioAndTextButStaysPositive() {
        let estimate = LiveUsageEstimate.tokens(inputAudioSeconds: 2, inputCharacters: 40,
                                                outputAudioSeconds: 3, outputCharacters: 80)
        XCTAssertGreaterThan(estimate.tokensIn, 0)
        XCTAssertGreaterThan(estimate.tokensOut, 0)
        XCTAssertEqual(estimate.tokensIn, 60)  // 2s * 25 + 40/4
        XCTAssertEqual(estimate.tokensOut, 95) // 3s * 25 + 80/4
    }
}

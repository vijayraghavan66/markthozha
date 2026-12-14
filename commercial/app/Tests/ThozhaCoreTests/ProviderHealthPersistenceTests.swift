import XCTest
@testable import ThozhaCore

final class ProviderHealthPersistenceTests: XCTestCase {
    func testQuotaCooldownSurvivesProviderHealthRecreationAndRecoversOnSuccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("provider-health-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let path = AppPaths(root: root).file("provider-health.json")
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let primary = ProviderHealth.healthKey(provider: "Gemini", model: "fixture-primary")
        let fallback = ProviderHealth.healthKey(provider: "Gemini", model: "fixture-fallback")

        let firstProcess = ProviderHealth()
        firstProcess.configurePersistence(url: path)
        firstProcess.recordRateLimit(primary, kind: .daily, retryAfter: 3600,
                                     detail: "daily quota exhausted", latencyMs: 3, retry: false, now: now)
        firstProcess.recordRateLimit(fallback, kind: .rpm, retryAfter: 120,
                                     detail: "requests per minute", latencyMs: 4, retry: false, now: now)

        let restartedProcess = ProviderHealth()
        restartedProcess.configurePersistence(url: path)
        XCTAssertEqual(restartedProcess.blockedUntil(primary, now: now), now.addingTimeInterval(3600))
        XCTAssertEqual(restartedProcess.blockedUntil(fallback, now: now), now.addingTimeInterval(120))
        let unavailable = restartedProcess.availability(provider: "Gemini", models: ["fixture-primary", "fixture-fallback"], now: now)
        XCTAssertFalse(unavailable.available)
        XCTAssertEqual(unavailable.kind, .rpm, "availability reports the earliest retry window across exhausted models")

        restartedProcess.record(primary, status: 200, latencyMs: 8, retry: false, now: now.addingTimeInterval(3601))
        let recoveredProcess = ProviderHealth()
        recoveredProcess.configurePersistence(url: path)
        XCTAssertNil(recoveredProcess.blockedUntil(primary, now: now.addingTimeInterval(3601)))
        XCTAssertEqual(recoveredProcess.blockedUntil(fallback, now: now), now.addingTimeInterval(120))
    }
}

import XCTest
@testable import ThozhaCore

final class ResourcePolicyTests: XCTestCase {
    func testTabIdleThresholdTightensUnderPressure() {
        XCTAssertEqual(ResourcePolicy.tabIdleThreshold(pressure: .normal, thermal: .nominal, lowPower: false), 600)
        XCTAssertEqual(ResourcePolicy.tabIdleThreshold(pressure: .normal, thermal: .nominal, lowPower: true), 300)
        XCTAssertEqual(ResourcePolicy.tabIdleThreshold(pressure: .normal, thermal: .serious, lowPower: false), 120)
        XCTAssertEqual(ResourcePolicy.tabIdleThreshold(pressure: .warning, thermal: .nominal, lowPower: false), 60)
        XCTAssertEqual(ResourcePolicy.tabIdleThreshold(pressure: .critical, thermal: .nominal, lowPower: false), 0)
    }

    func testMeterSlowsAfterSilenceAndSnapsBackOnSignal() {
        var c = ResourcePolicy.MeterCadence(settle: 3)
        XCTAssertFalse(c.tick(mic: 0, play: 0, testing: false))
        XCTAssertFalse(c.tick(mic: 0, play: 0, testing: false))
        XCTAssertTrue(c.tick(mic: 0, play: 0, testing: false))
        XCTAssertEqual(c.interval, ResourcePolicy.MeterCadence.idle)
        XCTAssertFalse(c.tick(mic: 0, play: 0, testing: false))
        XCTAssertTrue(c.tick(mic: 0.2, play: 0, testing: false), "speech onset restores full rate on the next tick")
        XCTAssertEqual(c.interval, ResourcePolicy.MeterCadence.active)
    }

    func testMicTestKeepsFullRate() {
        var c = ResourcePolicy.MeterCadence(settle: 1)
        for _ in 0..<10 { _ = c.tick(mic: 0, play: 0, testing: true) }
        XCTAssertEqual(c.interval, ResourcePolicy.MeterCadence.active)
    }
}

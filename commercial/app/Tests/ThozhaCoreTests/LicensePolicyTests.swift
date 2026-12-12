import XCTest
import CryptoKit
@testable import ThozhaCore

final class LicensePolicyTests: XCTestCase {
    func testRejectsInvalidSignedEntitlementsAndWrongEnvironment() throws {
        let key = Curve25519.Signing.PrivateKey()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func check(_ e: Entitlement, expected: LicenseStatus = .malformed, sandbox: Bool = true) throws {
            XCTAssertEqual(LicenseCodec.verify(try LicenseCodec.sign(e, key: key), publicKey: key.publicKey, now: now, expectedSandbox: sandbox), expected)
        }
        let valid = Entitlement(licenseID: "id", email: "", plan: .trial, issued: now.addingTimeInterval(-60), expires: now.addingTimeInterval(60), maxDevices: 1, sandbox: true)
        try check(valid, expected: .valid(valid))
        try check(valid, sandbox: false)
        var e = valid; e.expires = nil; try check(e)
        e = valid; e.expires = e.issued; try check(e)
        e = valid; e.maxDevices = 0; try check(e)
        e = valid; e.licenseID = "  "; try check(e)
        e = valid; e.issued = now.addingTimeInterval(600); e.expires = now.addingTimeInterval(1200); try check(e)
        XCTAssertEqual(LicenseCodec.verify(String(repeating: "A", count: 16_385), publicKey: key.publicKey, now: now), .malformed)
        e = valid; e.expires = now
        try check(e, expected: .expired(e))
    }
}

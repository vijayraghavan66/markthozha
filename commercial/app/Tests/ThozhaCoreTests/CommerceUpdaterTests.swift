import XCTest
import CryptoKit
@testable import ThozhaCore

final class UpdaterTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    let sys = OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)
    func manifest(build: Int, sha: String, size: Int, url: URL = URL(string: "https://example.invalid/T.dmg")!) -> UpdateManifest {
        UpdateManifest(version: "1.0.\(build)", build: build, minimumSystem: "14.0", artifactURL: url,
                       artifactSHA256: sha, artifactSize: size, channel: "sandbox", notes: "")
    }
    func testValidUpdateAndArtifact() throws {
        let body = Data("thozha-artifact".utf8)
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let f = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try body.write(to: f)
        let data = try UpdateVerifier.sign(manifest(build: 5, sha: sha, size: body.count), key: key)
        let m = try UpdateVerifier.verify(data, key: key.publicKey, channel: "sandbox", installedBuild: 4, highestSeenBuild: 4, system: sys)
        XCTAssertNoThrow(try UpdateVerifier.verifyArtifact(at: f, against: m))
        try Data("thozha-artifacX".utf8).write(to: f)
        XCTAssertThrowsError(try UpdateVerifier.verifyArtifact(at: f, against: m)) { XCTAssertEqual($0 as? UpdateError, .hashMismatch) }
        try Data("short".utf8).write(to: f)
        XCTAssertThrowsError(try UpdateVerifier.verifyArtifact(at: f, against: m)) { XCTAssertEqual($0 as? UpdateError, .sizeMismatch) }
    }
    func testRejectsForgedDowngradeAndInsecure() throws {
        let sha = String(repeating: "a", count: 64)
        let forged = try UpdateVerifier.sign(manifest(build: 9, sha: sha, size: 1), key: Curve25519.Signing.PrivateKey())
        XCTAssertThrowsError(try UpdateVerifier.verify(forged, key: key.publicKey, channel: "sandbox", installedBuild: 1, highestSeenBuild: 1, system: sys)) { XCTAssertEqual($0 as? UpdateError, .badSignature) }
        let old = try UpdateVerifier.sign(manifest(build: 3, sha: sha, size: 1), key: key)
        XCTAssertThrowsError(try UpdateVerifier.verify(old, key: key.publicKey, channel: "sandbox", installedBuild: 2, highestSeenBuild: 7, system: sys)) { XCTAssertEqual($0 as? UpdateError, .downgrade) }
        let http = try UpdateVerifier.sign(manifest(build: 9, sha: sha, size: 1, url: URL(string: "http://x/T.dmg")!), key: key)
        XCTAssertThrowsError(try UpdateVerifier.verify(http, key: key.publicKey, channel: "sandbox", installedBuild: 1, highestSeenBuild: 1, system: sys)) { XCTAssertEqual($0 as? UpdateError, .insecureURL) }
        XCTAssertThrowsError(try UpdateVerifier.verify(Data("{}".utf8), key: key.publicKey, channel: "sandbox", installedBuild: 1, highestSeenBuild: 1, system: sys))
    }
    func testResumeOnlyForSameManifest() {
        let a = Data("a".utf8), b = Data("b".utf8)
        let st = UpdateDownloadState(manifestSHA256: SHA256.hash(data: a).map { String(format: "%02x", $0) }.joined(), bytesWritten: 10, highestSeenBuild: 1)
        XCTAssertTrue(st.canResume(manifestData: a)); XCTAssertFalse(st.canResume(manifestData: b))
    }
}

final class CommerceTests: XCTestCase {
    let key = Curve25519.Signing.PrivateKey()
    let products = [Product(id: "monthly", plan: .monthly, priceMinor: 900, currency: "USD", periodDays: 30, maxDevices: 2)]
    func ledger() -> CommerceLedger {
        CommerceLedger(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), products: products, signingKey: key)
    }
    func ev(_ id: String, _ k: PaymentEvent.Kind, at: Date = Date(), sandbox: Bool = true) -> PaymentEvent {
        PaymentEvent(id: id, kind: k, customerEmail: "Beta@Example.com", productID: "monthly", subscriptionID: "sub1", sandbox: sandbox, created: at)
    }
    func testWebhookAuth() throws {
        let secret = Data("whsec".utf8), body = Data("{}".utf8)
        let h = WebhookAuth.sign(body: body, secret: secret, at: 1000)
        XCTAssertNoThrow(try WebhookAuth.verify(body: body, header: h, secret: secret, now: 1100))
        XCTAssertThrowsError(try WebhookAuth.verify(body: Data("{1}".utf8), header: h, secret: secret, now: 1100))
        XCTAssertThrowsError(try WebhookAuth.verify(body: body, header: h, secret: secret, now: 5000)) { XCTAssertEqual($0 as? CommerceError, .staleTimestamp) }
    }
    func testPurchaseToLicenseLifecycle() throws {
        let l = ledger(), t0 = Date()
        let tok = try XCTUnwrap(l.apply(ev("e1", .checkoutCompleted, at: t0)))
        XCTAssertNil(try l.apply(ev("e1", .checkoutCompleted, at: t0)))                 // idempotent replay
        guard case .valid(let ent) = LicenseCodec.verify(tok, publicKey: key.publicKey, now: t0) else { return XCTFail() }
        XCTAssertEqual(ent.email, "beta@example.com")
        XCTAssertEqual(LicenseCodec.verify(tok, publicKey: key.publicKey, now: t0.addingTimeInterval(31 * 86_400)), .expired(ent))
        let renewed = try XCTUnwrap(l.apply(ev("e2", .renewed, at: t0.addingTimeInterval(29 * 86_400))))
        XCTAssertTrue(LicenseCodec.verify(renewed, publicKey: key.publicKey, now: t0.addingTimeInterval(45 * 86_400)).isUsable)
        try l.activate(licenseID: ent.licenseID, device: "a"); try l.activate(licenseID: ent.licenseID, device: "b")
        XCTAssertThrowsError(try l.activate(licenseID: ent.licenseID, device: "c")) { XCTAssertEqual($0 as? CommerceError, .deviceLimit) }
        try l.deactivate(licenseID: ent.licenseID, device: "a"); XCTAssertNoThrow(try l.activate(licenseID: ent.licenseID, device: "c"))
        XCTAssertEqual(try l.restore(email: "BETA@example.com", now: t0).count, 1)
        try l.apply(ev("e3", .refunded))
        XCTAssertTrue(l.revokedLicenseIDs.contains(ent.licenseID))
        XCTAssertThrowsError(try l.restore(email: "beta@example.com", now: t0))
        XCTAssertEqual(LicenseGate.decide(status: .valid(ent), revoked: l.revokedLicenseIDs, lastRevocationCheck: t0, firstLaunch: t0, now: t0), .limited("License revoked"))
        XCTAssertThrowsError(try l.apply(ev("e4", .checkoutCompleted, sandbox: false))) { XCTAssertEqual($0 as? CommerceError, .notSandbox) }
        // Durable: a reopened ledger still treats e1 as processed.
        let reopened = CommerceLedger(url: l.url, products: products, signingKey: key)
        XCTAssertNil(try reopened.apply(ev("e1", .checkoutCompleted)))
    }
    func testGateTrialAndGrace() {
        let t0 = Date(), e = Entitlement(licenseID: "x", email: "a", plan: .monthly, issued: t0, expires: t0.addingTimeInterval(9e6), maxDevices: 1, sandbox: true)
        XCTAssertEqual(LicenseGate.decide(status: .noLicense, revoked: [], lastRevocationCheck: nil, firstLaunch: t0, now: t0.addingTimeInterval(3 * 86_400)), .trial(daysLeft: 11))
        XCTAssertEqual(LicenseGate.decide(status: .valid(e), revoked: [], lastRevocationCheck: t0, firstLaunch: t0, now: t0.addingTimeInterval(3 * 86_400)), .grace(daysLeft: 4))
        if case .limited = LicenseGate.decide(status: .valid(e), revoked: [], lastRevocationCheck: t0, firstLaunch: t0, now: t0.addingTimeInterval(9 * 86_400)) {} else { XCTFail() }
    }
}

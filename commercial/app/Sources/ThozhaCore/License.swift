import Foundation
import CryptoKit

/// Spec F-LIC. Offline-verifiable signed entitlements (Ed25519). The vendor
/// private key never ships in the app; only the public key is embedded.
public struct Entitlement: Codable, Equatable, Sendable {
    public enum Plan: String, Codable, Sendable { case trial, perpetual, monthly }
    public var licenseID: String
    public var email: String
    public var plan: Plan
    public var issued: Date
    public var expires: Date?        // nil = perpetual
    public var maxDevices: Int
    public var sandbox: Bool
    public init(licenseID: String, email: String, plan: Plan, issued: Date, expires: Date?, maxDevices: Int, sandbox: Bool) {
        self.licenseID = licenseID; self.email = email; self.plan = plan; self.issued = issued
        self.expires = expires; self.maxDevices = maxDevices; self.sandbox = sandbox
    }
}

public struct SignedLicense: Codable, Sendable {
    public var payload: String; public var signature: String
    public init(payload: String, signature: String) { self.payload = payload; self.signature = signature }
}

public enum LicenseStatus: Equatable, Sendable {
    case valid(Entitlement), expired(Entitlement), invalidSignature, malformed, noLicense
    public var isUsable: Bool { if case .valid = self { return true }; return false }
}

public enum LicenseCodec {
    static func encoder() -> JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }
    static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    public static func sign(_ e: Entitlement, key: Curve25519.Signing.PrivateKey) throws -> String {
        let payload = try encoder().encode(e)
        let sig = try key.signature(for: payload)
        let lic = SignedLicense(payload: payload.base64EncodedString(), signature: sig.base64EncodedString())
        return "THZ1." + (try encoder().encode(lic)).base64EncodedString()
    }

    public static func verify(_ token: String, publicKey: Curve25519.Signing.PublicKey, now: Date = Date()) -> LicenseStatus {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("THZ1."), let outer = Data(base64Encoded: String(t.dropFirst(5))),
              let lic = try? decoder().decode(SignedLicense.self, from: outer),
              let payload = Data(base64Encoded: lic.payload), let sig = Data(base64Encoded: lic.signature)
        else { return .malformed }
        guard publicKey.isValidSignature(sig, for: payload) else { return .invalidSignature }
        guard let e = try? decoder().decode(Entitlement.self, from: payload) else { return .malformed }
        if let exp = e.expires, exp < now { return .expired(e) }
        return .valid(e)
    }

    /// Public key of the sandbox signing authority (development only). The
    /// production key will be generated offline by the vendor before release.
    public static let sandboxPublicKeyBase64 = "SANDBOX_KEY_PLACEHOLDER"
}

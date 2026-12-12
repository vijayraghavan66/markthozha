import Foundation
import CryptoKit

/// Spec F-UPD. Signed update manifests. The app embeds only the vendor's Ed25519
/// verification key; the signing key stays offline. Nothing downloaded is executed
/// or installed unless the manifest signature, version policy and artifact SHA-256
/// all verify. Installation itself is delegated to the user (open the verified DMG);
/// no silent self-replacement of a signed bundle.
public struct UpdateManifest: Codable, Equatable, Sendable {
    public var version: String          // semantic "major.minor.patch"
    public var build: Int               // strictly increasing
    public var minimumSystem: String    // e.g. "14.0"
    public var artifactURL: URL
    public var artifactSHA256: String   // lowercase hex
    public var artifactSize: Int
    public var channel: String          // "sandbox" or "production"
    public var notes: String
    public init(version: String, build: Int, minimumSystem: String, artifactURL: URL, artifactSHA256: String,
                artifactSize: Int, channel: String, notes: String) {
        self.version = version; self.build = build; self.minimumSystem = minimumSystem; self.artifactURL = artifactURL
        self.artifactSHA256 = artifactSHA256; self.artifactSize = artifactSize; self.channel = channel; self.notes = notes
    }
}

public enum UpdateError: Error, Equatable, Sendable {
    case malformed, badSignature, wrongChannel, downgrade, notNewer, unsupportedSystem
    case insecureURL, sizeMismatch, hashMismatch, tooLarge
}

public enum UpdateVerifier {
    static let maxArtifact = 2_000_000_000
    static func enc() -> JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }

    public static func sign(_ m: UpdateManifest, key: Curve25519.Signing.PrivateKey) throws -> Data {
        let payload = try enc().encode(m)
        let sig = try key.signature(for: payload)
        return try enc().encode(["payload": payload.base64EncodedString(), "signature": sig.base64EncodedString()])
    }

    /// Verifies signature and policy. `installedBuild` comes from the running bundle;
    /// `highestSeenBuild` is persisted so a replayed older manifest cannot downgrade.
    public static func verify(_ data: Data, key: Curve25519.Signing.PublicKey, channel: String,
                              installedBuild: Int, highestSeenBuild: Int, system: OperatingSystemVersion) throws -> UpdateManifest {
        guard data.count <= 65_536,
              let outer = try? JSONDecoder().decode([String: String].self, from: data),
              let p = outer["payload"].flatMap({ Data(base64Encoded: $0) }),
              let s = outer["signature"].flatMap({ Data(base64Encoded: $0) }) else { throw UpdateError.malformed }
        guard key.isValidSignature(s, for: p) else { throw UpdateError.badSignature }
        guard let m = try? JSONDecoder().decode(UpdateManifest.self, from: p),
              m.artifactSHA256.count == 64, m.artifactSHA256.allSatisfy({ $0.isHexDigit }),
              m.artifactSize > 0 else { throw UpdateError.malformed }
        guard m.artifactSize <= maxArtifact else { throw UpdateError.tooLarge }
        guard m.channel == channel else { throw UpdateError.wrongChannel }
        guard m.artifactURL.scheme == "https" || (channel == "sandbox" && m.artifactURL.isFileURL) else { throw UpdateError.insecureURL }
        guard m.build >= highestSeenBuild else { throw UpdateError.downgrade }
        guard m.build > installedBuild else { throw UpdateError.notNewer }
        let parts = m.minimumSystem.split(separator: ".").compactMap { Int($0) }
        let need = OperatingSystemVersion(majorVersion: parts.first ?? 0, minorVersion: parts.count > 1 ? parts[1] : 0, patchVersion: 0)
        if (system.majorVersion, system.minorVersion) < (need.majorVersion, need.minorVersion) { throw UpdateError.unsupportedSystem }
        return m
    }

    /// Streams the file through SHA-256; a partial/corrupt/swapped download is rejected.
    public static func verifyArtifact(at url: URL, against m: UpdateManifest) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attrs[.size] as? Int) == m.artifactSize else { throw UpdateError.sizeMismatch }
        let h = try FileHandle(forReadingFrom: url); defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == m.artifactSHA256.lowercased() else { throw UpdateError.hashMismatch }
    }
}

/// Download state persisted next to the partial file, so an interrupted download resumes
/// only for the *same* signed manifest; a changed manifest discards the partial file.
public struct UpdateDownloadState: Codable, Equatable, Sendable {
    public var manifestSHA256: String
    public var bytesWritten: Int
    public var highestSeenBuild: Int
    public init(manifestSHA256: String, bytesWritten: Int, highestSeenBuild: Int) {
        self.manifestSHA256 = manifestSHA256; self.bytesWritten = bytesWritten; self.highestSeenBuild = highestSeenBuild
    }
    public func canResume(manifestData: Data) -> Bool {
        SHA256.hash(data: manifestData).map { String(format: "%02x", $0) }.joined() == manifestSHA256
    }
}

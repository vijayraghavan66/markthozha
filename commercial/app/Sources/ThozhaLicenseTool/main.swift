import Foundation
import CryptoKit
import Darwin
import ThozhaCore

// Local sandbox issuer only. Private keys are created once with owner-only
// permissions, never shipped with the application, and must be backed up safely.
let args = CommandLine.arguments
func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(2) }
func createKeyPair(_ dir: URL) throws -> String {
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let privateURL = dir.appendingPathComponent("sandbox.key"), publicURL = dir.appendingPathComponent("sandbox.pub")
    let privateFD = open(privateURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard privateFD >= 0 else { throw NSError(domain: "ThozhaIssuer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refusing to replace an existing or inaccessible sandbox private key."]) }
    let privateFile = FileHandle(fileDescriptor: privateFD, closeOnDealloc: true)
    let publicFD = open(publicURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard publicFD >= 0 else {
        try? privateFile.close(); try? fm.removeItem(at: privateURL)
        throw NSError(domain: "ThozhaIssuer", code: 2, userInfo: [NSLocalizedDescriptionKey: "Refusing to replace an existing or inaccessible sandbox public key."])
    }
    let publicFile = FileHandle(fileDescriptor: publicFD, closeOnDealloc: true)
    do {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        try privateFile.write(contentsOf: Data(key.rawRepresentation.base64EncodedString().utf8))
        try publicFile.write(contentsOf: Data(pub.utf8))
        try privateFile.synchronize(); try publicFile.synchronize()
        try privateFile.close(); try publicFile.close()
        return pub
    } catch {
        try? privateFile.close(); try? publicFile.close()
        try? fm.removeItem(at: privateURL); try? fm.removeItem(at: publicURL)
        throw error
    }
}
func signingKey(_ dir: URL) throws -> Curve25519.Signing.PrivateKey {
    let raw = try String(contentsOf: dir.appendingPathComponent("sandbox.key"), encoding: .utf8)
    guard let bytes = Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: bytes) else {
        throw NSError(domain: "ThozhaIssuer", code: 3, userInfo: [NSLocalizedDescriptionKey: "Sandbox private key is malformed."])
    }
    return key
}
guard args.count >= 2 else { die("usage: keygen|issue|verify") }
do {
    switch args[1] {
    case "keygen":
        guard args.count == 3 else { die("keygen <dir>") }
        print(try createKeyPair(URL(fileURLWithPath: args[2])))
    case "issue":
        guard (5...6).contains(args.count), let plan = Entitlement.Plan(rawValue: args[4]),
              !args[3].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, args[3].utf8.count <= 320 else {
            die("issue <dir> <email> trial|perpetual|monthly [days]")
        }
        let days: Double?
        if args.count == 6 {
            guard let d = Double(args[5]), d.isFinite, d >= 1, d <= 36500 else { die("days must be between 1 and 36500") }
            days = d
        } else { days = plan == .perpetual ? nil : (plan == .trial ? 14 : 31) }
        let key = try signingKey(URL(fileURLWithPath: args[2]))
        let e = Entitlement(licenseID: newID("lic"), email: args[3], plan: plan, issued: Date(),
                            expires: days.map { Date().addingTimeInterval($0 * 86400) }, maxDevices: 2, sandbox: true)
        print(try LicenseCodec.sign(e, key: key))
    case "verify":
        guard args.count == 4, let d = Data(base64Encoded: args[2]), let pk = try? Curve25519.Signing.PublicKey(rawRepresentation: d) else { die("verify <pub> <token>") }
        let status = LicenseCodec.verify(args[3], publicKey: pk)
        guard status.isUsable else { die("License is invalid, expired, or not a sandbox license.") }
        print("Sandbox license valid")
    default: die("unknown command")
    }
} catch { die(error.localizedDescription) }

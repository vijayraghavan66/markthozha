import Foundation
import CryptoKit
import ThozhaCore

// Sandbox license issuer (vendor-side tool, never shipped in the app bundle).
// Usage:
//   thozha-license keygen <dir>                 -> writes sandbox.key (0600) and sandbox.pub
//   thozha-license issue <dir> <email> <plan> [days]
//   thozha-license verify <pubBase64> <token>
let args = CommandLine.arguments
func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(2) }
guard args.count >= 2 else { die("usage: keygen|issue|verify") }

switch args[1] {
case "keygen":
    guard args.count == 3 else { die("keygen <dir>") }
    let dir = URL(fileURLWithPath: args[2]); let k = Curve25519.Signing.PrivateKey()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let kp = dir.appendingPathComponent("sandbox.key")
    try k.rawRepresentation.base64EncodedString().write(to: kp, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kp.path)
    try k.publicKey.rawRepresentation.base64EncodedString().write(to: dir.appendingPathComponent("sandbox.pub"), atomically: true, encoding: .utf8)
    print(k.publicKey.rawRepresentation.base64EncodedString())
case "issue":
    guard args.count >= 5, let plan = Entitlement.Plan(rawValue: args[4]) else { die("issue <dir> <email> trial|perpetual|monthly [days]") }
    let raw = try String(contentsOf: URL(fileURLWithPath: args[2]).appendingPathComponent("sandbox.key"), encoding: .utf8)
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: raw.trimmingCharacters(in: .whitespacesAndNewlines))!)
    let days = args.count > 5 ? Double(args[5]) : (plan == .perpetual ? nil : (plan == .trial ? 14 : 31))
    let e = Entitlement(licenseID: newID("lic"), email: args[3], plan: plan, issued: Date(),
                        expires: days.map { Date().addingTimeInterval($0 * 86400) }, maxDevices: 2, sandbox: true)
    print(try LicenseCodec.sign(e, key: key))
case "verify":
    guard args.count == 4, let d = Data(base64Encoded: args[2]), let pk = try? Curve25519.Signing.PublicKey(rawRepresentation: d) else { die("verify <pub> <token>") }
    print(LicenseCodec.verify(args[3], publicKey: pk))
default: die("unknown command")
}

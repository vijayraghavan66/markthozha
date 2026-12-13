import Foundation
import Security

/// Persisted pairing binds the exact extension install ID in addition to the
/// native-host's exact Chrome extension-origin allowlist.
public final class BrowserPairingState: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var code: String?
    private var expires: Date?
    private var attemptsRemaining = 5
    private let pairedKey = "browserCompanion.paired.v1"
    private let clientKey = "browserCompanion.client.v1"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public var isPaired: Bool { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: pairedKey) }
    public var pairedClientID: String? { lock.lock(); defer { lock.unlock() }; return defaults.string(forKey: clientKey) }
    public func issueCode(now: Date = Date()) -> String? {
        var random = [UInt8](repeating: 0, count: 4)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { return nil }
        let bits = UInt32(random[0]) << 24 | UInt32(random[1]) << 16 | UInt32(random[2]) << 8 | UInt32(random[3])
        let value = String(format: "%08u", bits % 100_000_000)
        lock.lock(); code = value; expires = now.addingTimeInterval(300); attemptsRemaining = 5
        defaults.set(false, forKey: pairedKey); defaults.removeObject(forKey: clientKey); lock.unlock()
        return value
    }
    public func approve(_ candidate: String, clientID: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !clientID.isEmpty, clientID.utf8.count <= 128,
              let expected = code, let expires, now <= expires, attemptsRemaining > 0 else { return false }
        let matches = candidate.utf8.count == expected.utf8.count &&
            candidate.withCString({ a in expected.withCString { b in constantTimeEqual(a, b, expected.utf8.count) } })
        guard matches else {
            attemptsRemaining -= 1
            if attemptsRemaining == 0 { code = nil; self.expires = nil }
            return false
        }
        code = nil; self.expires = nil; attemptsRemaining = 0
        defaults.set(clientID, forKey: clientKey); defaults.set(true, forKey: pairedKey); return true
    }
    public func accepts(_ clientID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return defaults.bool(forKey: pairedKey) && defaults.string(forKey: clientKey) == clientID
    }
    public func unpair() { lock.lock(); code = nil; expires = nil; attemptsRemaining = 0; defaults.set(false, forKey: pairedKey); defaults.removeObject(forKey: clientKey); lock.unlock() }
    private func constantTimeEqual(_ a: UnsafePointer<CChar>, _ b: UnsafePointer<CChar>, _ count: Int) -> Bool {
        var difference: UInt8 = 0
        for i in 0..<count { difference |= UInt8(bitPattern: a[i]) ^ UInt8(bitPattern: b[i]) }
        return difference == 0
    }
}

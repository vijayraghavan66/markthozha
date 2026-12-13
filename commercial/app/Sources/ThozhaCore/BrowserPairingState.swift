import Foundation
import Security

/// Small persisted pairing state. The extension ID is separately restricted by
/// Chrome's native-host allowlist; this code is single-use and short-lived.
public final class BrowserPairingState: @unchecked Sendable {
    private let lock = NSLock()
    private let defaults: UserDefaults
    private var code: String?
    private var expires: Date?
    private var attemptsRemaining = 5
    private let pairedKey = "browserCompanion.paired.v1"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    public var isPaired: Bool { lock.lock(); defer { lock.unlock() }; return defaults.bool(forKey: pairedKey) }
    public func issueCode(now: Date = Date()) -> String? {
        var random = [UInt8](repeating: 0, count: 4)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else { return nil }
        let bits = UInt32(random[0]) << 24 | UInt32(random[1]) << 16 | UInt32(random[2]) << 8 | UInt32(random[3])
        let value = String(format: "%08u", bits % 100_000_000)
        lock.lock(); code = value; expires = now.addingTimeInterval(300); attemptsRemaining = 5
        defaults.set(false, forKey: pairedKey); lock.unlock()
        return value
    }
    public func approve(_ candidate: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let expected = code, let expires, now <= expires, attemptsRemaining > 0 else { return false }
        let matches = candidate.utf8.count == expected.utf8.count &&
            candidate.withCString({ a in expected.withCString { b in constantTimeEqual(a, b, expected.utf8.count) } })
        guard matches else {
            attemptsRemaining -= 1
            if attemptsRemaining == 0 { code = nil; self.expires = nil }
            return false
        }
        code = nil; self.expires = nil; attemptsRemaining = 0; defaults.set(true, forKey: pairedKey); return true
    }
    public func unpair() { lock.lock(); code = nil; expires = nil; attemptsRemaining = 0; defaults.set(false, forKey: pairedKey); lock.unlock() }
    private func constantTimeEqual(_ a: UnsafePointer<CChar>, _ b: UnsafePointer<CChar>, _ count: Int) -> Bool {
        var difference: UInt8 = 0
        for i in 0..<count { difference |= UInt8(bitPattern: a[i]) ^ UInt8(bitPattern: b[i]) }
        return difference == 0
    }
}

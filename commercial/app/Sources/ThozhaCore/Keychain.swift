import Foundation
import Security

/// Spec F-CRED. Credentials live only in the Keychain under the Preview's own
/// service namespace — never in JSON, logs or the repository.
public protocol SecretStore: Sendable {
    func set(_ value: String, for account: String) throws
    func get(_ account: String) -> String?
    func delete(_ account: String)
}

public struct KeychainStore: SecretStore {
    public let service: String
    public init(service: String = "\(AppPaths.bundleID).credentials") { self.service = service }

    private func base(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func set(_ value: String, for account: String) throws {
        delete(account)
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(st)) }
    }

    public func get(_ account: String) -> String? {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    public func delete(_ account: String) { SecItemDelete(base(account) as CFDictionary) }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var d: [String: String] = [:]; private let l = NSLock()
    public init() {}
    public func set(_ v: String, for a: String) throws { l.lock(); d[a] = v; l.unlock() }
    public func get(_ a: String) -> String? { l.lock(); defer { l.unlock() }; return d[a] }
    public func delete(_ a: String) { l.lock(); d[a] = nil; l.unlock() }
}

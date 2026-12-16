import Foundation
import Security
import LocalAuthentication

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
        let attributes = [kSecValueData as String: Data(value.utf8)] as CFDictionary
        let updated = SecItemUpdate(base(account) as CFDictionary, attributes)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(updated))
        }
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(q as CFDictionary, nil)
        if added == errSecSuccess { return }
        // Another writer may have inserted the same account between Update and Add.
        // This `set` call represents an explicit user replacement, so update that item;
        // otherwise keep the old value intact and report the Keychain error.
        if added == errSecDuplicateItem {
            let racedUpdate = SecItemUpdate(base(account) as CFDictionary, attributes)
            if racedUpdate == errSecSuccess { return }
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(racedUpdate))
        }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(added))
    }

    /// Inserts a credential only when the service/account pair is absent.
    /// Used by migrations so an existing Keychain credential is never replaced.
    @discardableResult
    public func insertIfAbsent(_ value: String, for account: String) throws -> Bool {
        var q = base(account)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        if status == errSecSuccess { return true }
        if status == errSecDuplicateItem { return false }
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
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

/// Outcome of a single raw Keychain read, so callers can tell "absent" from "denied".
public enum KeychainRead: Sendable { case value(String), missing, denied(OSStatus) }

extension KeychainStore {
    public func read(_ account: String, allowInteraction: Bool = false) -> KeychainRead {
        var q = base(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            q[kSecUseAuthenticationContext as String] = context
        }
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        switch st {
        case errSecSuccess:
            if let d = out as? Data, let s = String(data: d, encoding: .utf8) { return .value(s) }
            return .missing
        case errSecItemNotFound: return .missing
        default: return .denied(st)   // user cancelled / auth failed / interaction not allowed
        }
    }
}

/// Spec F-CRED-2. The single credential manager for the whole process.
/// - Each account is read from the Keychain at most once per session (one possible prompt).
/// - Concurrent first reads of the same account share one Keychain call (no duplicate dialogs).
/// - A denial is remembered for the session: no re-prompting from renders, timers or providers.
/// - set/delete update the cache immediately; `retry` is the only way to ask again after a denial.
/// Values live only in process memory; nothing is logged.
public final class CachedSecretStore: SecretStore, @unchecked Sendable {
    public enum State: Sendable, Equatable { case unknown, present, missing, denied }
    private let backing: KeychainStore
    private let readValue: @Sendable (String) -> KeychainRead
    private let lock = NSLock()
    private let readLock = NSLock()          // serialises actual Keychain reads
    private var cache: [String: String] = [:]
    private var state: [String: State] = [:]
    private var readsScheduled = Set<String>()
    private var stateChangeHandler: (@Sendable (String, State) -> Void)?
    public private(set) var keychainReads = 0 // diagnostics: count only, never values

    public init(backing: KeychainStore = KeychainStore(), read: (@Sendable (String) -> KeychainRead)? = nil) {
        self.backing = backing
        self.readValue = read ?? { account in backing.read(account) }
    }

    /// Registers a content-free readiness callback. Credential bytes are never passed.
    public func setStateChangeHandler(_ handler: (@Sendable (String, State) -> Void)?) {
        lock.lock(); stateChangeHandler = handler; lock.unlock()
    }

    public func status(_ account: String) -> State { lock.lock(); defer { lock.unlock() }; return state[account] ?? .unknown }

    public func get(_ account: String) -> String? {
        lock.lock()
        if let s = state[account], s != .unknown { let v = cache[account]; lock.unlock(); return v }
        if Thread.isMainThread {
            let schedule = readsScheduled.insert(account).inserted
            lock.unlock()
            if schedule { DispatchQueue.global(qos: .utility).async { _ = self.resolve(account) } }
            return nil
        }
        lock.unlock()
        return resolve(account)
    }

    private func resolve(_ account: String) -> String? {
        readLock.lock(); defer { readLock.unlock() }
        lock.lock()   // another thread may have resolved it while we waited
        if let s = state[account], s != .unknown { let v = cache[account]; lock.unlock(); return v }
        lock.unlock()
        let r = readValue(account)
        lock.lock()
        keychainReads += 1
        var newState: State
        switch r {
        case .value(let v):
            cache[account] = v; state[account] = .present; newState = .present
        case .missing: state[account] = .missing; newState = .missing
        case .denied: state[account] = .denied; newState = .denied
        }
        readsScheduled.remove(account)
        let value = cache[account]
        let handler = stateChangeHandler
        lock.unlock()
        handler?(account, newState)
        return value
    }

    public func set(_ value: String, for account: String) throws {
        try backing.set(value, for: account)
        lock.lock(); cache[account] = value; state[account] = .present; readsScheduled.remove(account); let handler = stateChangeHandler; lock.unlock()
        handler?(account, .present)
    }

    public func delete(_ account: String) {
        backing.delete(account)
        lock.lock(); cache[account] = nil; state[account] = .missing; readsScheduled.remove(account); let handler = stateChangeHandler; lock.unlock()
        handler?(account, .missing)
    }

    /// Items written by another binary (tests, the self-test harness, an older ad-hoc build)
    /// carry that binary in their access list, so the app is prompted on every read.
    /// After one successful (user-approved) read, rewrite the item once from this app so its
    /// own signed identity becomes the trusted owner. Same value, same service/account.
    public var adoptKey: String? = "\(AppPaths.bundleID).kc-adopted.v1"
    private func adoptIfNeeded(_ account: String, _ value: String) {
        guard let k = adoptKey else { return }
        let d = UserDefaults.standard
        var done = Set(d.stringArray(forKey: k) ?? [])
        guard !done.contains(account) else { return }
        if (try? backing.set(value, for: account)) != nil { done.insert(account); d.set(Array(done), forKey: k) }
    }

    /// Explicit, potentially interactive read. Call off the UI thread.
    /// Passive reads continue returning the cached denial while the prompt is open.
    @discardableResult
    public func retry(_ account: String) -> Bool {
        let r = backing.read(account, allowInteraction: true)
        lock.lock()
        keychainReads += 1
        // A concurrent save or delete must take precedence over the prompt.
        guard state[account] == .denied else {
            let present = state[account] == .present
            lock.unlock()
            return present
        }
        let handler = stateChangeHandler
        var newState: State = .denied
        let result: Bool
        switch r {
        case .value(let value): cache[account] = value; state[account] = .present; newState = .present; readsScheduled.remove(account); result = true
        case .missing: state[account] = .missing; newState = .missing; readsScheduled.remove(account); result = false
        case .denied: result = false
        }
        lock.unlock()
        handler?(account, newState)
        return result
    }
}

/// Optional read-state surface for setup UIs that need to distinguish an absent
/// credential from a Keychain access denial without exposing the stored value.
public protocol SecretStoreReadStatusProviding: SecretStore {
    func readStatus(for account: String) -> CachedSecretStore.State
}

extension CachedSecretStore: SecretStoreReadStatusProviding {
    public func readStatus(for account: String) -> State { status(account) }
}

public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private var d: [String: String] = [:]; private let l = NSLock()
    public init() {}
    public func set(_ v: String, for a: String) throws { l.lock(); d[a] = v; l.unlock() }
    public func get(_ a: String) -> String? { l.lock(); defer { l.unlock() }; return d[a] }
    public func delete(_ a: String) { l.lock(); d[a] = nil; l.unlock() }
}

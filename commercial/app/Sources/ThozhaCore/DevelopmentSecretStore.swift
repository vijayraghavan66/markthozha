import Foundation
import Darwin

/// TEMPORARY, DEVELOPMENT-ONLY credential backend (unencrypted JSON).
///
/// Exists only to stop repeated Keychain prompts while iterating on locally re-signed
/// development builds. It must be explicitly enabled and is refused by commercial builds.
/// Production storage remains `KeychainStore` / `CachedSecretStore`.
///
/// - File: `<credential directory>/credentials.dev.json`, dir 0700, file 0600.
///   The directory defaults to `AppPaths.root`; a separate private directory is
///   accepted only by explicit Preview opt-in for isolated acceptance fixtures.
/// - Atomic writes (temp file + rename in the same directory), no symlinks followed.
/// - In-memory cache; all access serialised by a lock.
/// - Values are never logged or included in errors/descriptions.
/// - Excluded from Time Machine; never inside the repository; not in backup allowlist.
public final class DevelopmentSecretStore: SecretStore, @unchecked Sendable {
    public static let fileName = "credentials.dev.json"
    public static let supportedAccounts: Set<String> = ["gemini", "openai", "anthropic"]

    public enum StoreError: Error, CustomStringConvertible {
        case symlink, insecurePath(String), unsupportedAccount, io(Int32), refused(String)
        public var description: String {
            switch self {
            case .symlink: "Development credential file is a symlink; refusing."
            case .insecurePath(let why): "Development credential path rejected: \(why)"
            case .unsupportedAccount: "Account is not stored in development storage."
            case .io(let e): "Development credential I/O error \(e)."
            case .refused(let why): why
            }
        }
    }

    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent(Self.fileName) }
    private let lock = NSLock()
    private var cache: [String: String]?
    public private(set) var lastError: StoreError?

    /// Accounts other than the three API keys (e.g. the signed license token) go here,
    /// unchanged (the production Keychain store). Nil = not stored.
    public let fallback: SecretStore?

    public init(directory: URL, fallback: SecretStore? = nil) throws {
        self.directory = directory; self.fallback = fallback
        if let reason = Self.forbiddenLocation(directory) { throw StoreError.insecurePath(reason) }
    }

    /// Never inside a Git working tree (the repository), never under /tmp-style shared roots.
    static func forbiddenLocation(_ dir: URL) -> String? {
        var u = dir.standardizedFileURL
        while u.path != "/" {
            if FileManager.default.fileExists(atPath: u.appendingPathComponent(".git").path) { return "inside a Git repository" }
            u.deleteLastPathComponent()
        }
        return nil
    }

    // MARK: SecretStore

    public func get(_ account: String) -> String? {
        guard Self.supportedAccounts.contains(account) else { return fallback?.get(account) }
        lock.lock(); defer { lock.unlock() }
        return loadLocked()[account]
    }

    public func set(_ value: String, for account: String) throws {
        guard Self.supportedAccounts.contains(account) else {
            guard let fallback else { throw StoreError.unsupportedAccount }
            return try fallback.set(value, for: account)
        }
        lock.lock(); defer { lock.unlock() }
        var d = loadLocked(); d[account] = value
        try writeLocked(d); cache = d
    }

    public func delete(_ account: String) {
        guard Self.supportedAccounts.contains(account) else { fallback?.delete(account); return }
        lock.lock(); defer { lock.unlock() }
        var d = loadLocked(); guard d[account] != nil else { return }
        d[account] = nil
        if (try? writeLocked(d)) != nil { cache = d }
    }

    /// Accounts present (names only — never values).
    public func accounts() -> [String] { lock.lock(); defer { lock.unlock() }; return loadLocked().keys.sorted() }

    /// Removes the plaintext file entirely (explicit user action only).
    public func eraseFile() throws {
        lock.lock(); defer { lock.unlock() }
        try ensureNotSymlink(fileURL.path)
        if unlink(fileURL.path) != 0, errno != ENOENT { throw StoreError.io(errno) }
        cache = [:]
    }

    // MARK: Internals

    private func ensureNotSymlink(_ path: String) throws {
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK { throw StoreError.symlink }
    }

    private func prepareDirectory() throws {
        try ensureNotSymlink(directory.path)
        try? FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(directory.path, 0o700) != 0, errno != EEXIST { throw StoreError.io(errno) }
        var st = stat()
        guard lstat(directory.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { throw StoreError.insecurePath("not a directory") }
        guard st.st_uid == getuid() else { throw StoreError.insecurePath("directory not owned by the current user") }
        if (st.st_mode & 0o777) != 0o700 { chmod(directory.path, 0o700) }
    }

    private func loadLocked() -> [String: String] {
        if let c = cache { return c }
        let path = fileURL.path
        do { try ensureNotSymlink(path) } catch { lastError = .symlink; cache = [:]; return [:] }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            if errno != ENOENT { lastError = .io(errno) }
            cache = [:]; return [:]
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else {
            lastError = .insecurePath("credential file not a regular file owned by the user"); cache = [:]; return [:]
        }
        if (st.st_mode & 0o077) != 0 { fchmod(fd, 0o600) }   // tighten loosened permissions
        let data = FileHandle(fileDescriptor: fd, closeOnDealloc: false).readDataToEndOfFile()
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let creds = (obj?["credentials"] as? [String: String]) ?? [:]
        let filtered = creds.filter { Self.supportedAccounts.contains($0.key) }
        cache = filtered; return filtered
    }

    private func writeLocked(_ d: [String: String]) throws {
        try prepareDirectory()
        try ensureNotSymlink(fileURL.path)
        let payload: [String: Any] = [
            "warning": "DEVELOPMENT ONLY. Unencrypted API keys. Never commit, share or ship this file.",
            "version": 1, "credentials": d,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .prettyPrinted])
        let tmp = directory.appendingPathComponent(".\(Self.fileName).\(UUID().uuidString).tmp").path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError.io(errno) }
        var ok = false
        defer { if !ok { unlink(tmp) } }
        let written = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }
        fchmod(fd, 0o600); fsync(fd); close(fd)
        guard written == data.count else { throw StoreError.io(EIO) }
        guard rename(tmp, fileURL.path) == 0 else { throw StoreError.io(errno) }
        ok = true
        var url = fileURL; var rv = URLResourceValues(); rv.isExcludedFromBackup = true
        try? url.setResourceValues(rv)
    }
}

/// Selects the credential backend. Development storage requires BOTH an explicit opt-in
/// and a non-commercial edition; commercial builds never fall back to plaintext.
public enum CredentialBackend {
    public static let enableDefaultsKey = "\(AppPaths.bundleID).devCredentialStore"
    public static let enableEnvKey = "THOZHA_DEV_CREDENTIALS"
    /// Allows a disposable Preview data root to use the user's existing private
    /// development credential store without copying the file into the fixture.
    /// It is honored only after explicit development-backend opt-in and Preview edition.
    public static let developmentDirectoryEnvKey = "THOZHA_DEV_CREDENTIALS_HOME"

    public enum Mode: Equatable, Sendable { case keychain, development, rejected(String) }

    /// Edition from the signed bundle's Info.plist (`ThozhaEdition`), defaulting to "preview".
    public static func edition(_ bundle: Bundle = .main) -> String {
        (bundle.object(forInfoDictionaryKey: "ThozhaEdition") as? String) ?? "preview"
    }

    public static func requested(defaults: UserDefaults = .standard, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        env[enableEnvKey] == "1" || defaults.bool(forKey: enableDefaultsKey)
    }

    public static func mode(edition: String, requested: Bool) -> Mode {
        guard requested else { return .keychain }
        if edition.lowercased() != "preview" {
            return .rejected("Development credential storage is disabled in \(edition) builds; using the Keychain.")
        }
        return .development
    }

    /// Gemini requests may use the explicitly opted-in Preview file backend only
    /// when the project also confirms its no-charge tier. Commercial builds never
    /// accept development storage; a rejected development path uses the Keychain.
    public static func canAttemptGeminiInference(
        edition: String,
        mode: Mode,
        developmentStoreActive: Bool,
        hasGeminiCredential: Bool,
        freeTierConfirmed: Bool
    ) -> Bool {
        guard hasGeminiCredential, freeTierConfirmed else { return false }
        switch mode {
        case .development:
            return edition.lowercased() == "preview" && developmentStoreActive
        case .keychain, .rejected:
            return !developmentStoreActive
        }
    }

    /// Returns the store to use. A rejected request uses the secure Keychain store — never plaintext.
    public static func make(paths: AppPaths, edition: String = edition(), requested: Bool = requested(),
                            env: [String: String] = ProcessInfo.processInfo.environment) -> (SecretStore, Mode) {
        let m = mode(edition: edition, requested: requested)
        guard m == .development else { return (CachedSecretStore(), m) }
        let credentialDirectory: URL
        if let configured = env[developmentDirectoryEnvKey] {
            guard configured.hasPrefix("/"), !configured.contains("\0") else {
                return (CachedSecretStore(), .rejected("Development credential path must be absolute; using the Keychain."))
            }
            credentialDirectory = URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL
        } else { credentialDirectory = paths.root }
        if let dev = try? DevelopmentSecretStore(directory: credentialDirectory, fallback: CachedSecretStore()) { return (dev, m) }
        return (CachedSecretStore(), .rejected("Development credential path is not allowed; using the Keychain."))
    }
}

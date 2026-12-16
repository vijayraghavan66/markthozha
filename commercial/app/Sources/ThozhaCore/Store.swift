import Foundation

/// Current process-local persistence problems, including failures at startup
/// before the UI has subscribed to notifications. Contains no document data.
public final class PersistenceHealth: @unchecked Sendable {
    public static let shared = PersistenceHealth()
    public static let changeNotification = Notification.Name("ThozhaPersistenceFailure")
    private let lock = NSLock()
    private let notifications = DispatchQueue(label: "com.thozha.persistence.health")
    private var failures: [URL: String] = [:]
    private init() {}
    public var messages: [String] { lock.lock(); defer { lock.unlock() }; return failures.values.sorted() }
    fileprivate func set(_ message: String?, for url: URL) {
        lock.lock()
        let changed = failures[url] != message
        failures[url] = message
        lock.unlock()
        // Observers may inspect health or update UI. Never call them under
        // either this lock or a calling store's lock.
        if changed {
            notifications.async {
                NotificationCenter.default.post(name: Self.changeNotification, object: nil)
            }
        }
    }
}

/// Isolated application-data location. The commercial edition never reads the
/// personal edition's directories; migration is a separate explicit import.
public struct AppPaths: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public static let bundleID = "com.vijayraghavan.thozha.preview"

    public static func `default`() -> AppPaths {
        if let override = ProcessInfo.processInfo.environment["THOZHA_PREVIEW_HOME"] {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(root: base.appendingPathComponent("Thozha Preview", isDirectory: true))
    }

    /// The installed Preview retains its existing pairing preferences. Isolated
    /// development profiles get a deterministic separate domain so a stale pairing
    /// from the installed app cannot masquerade as a connected test companion.
    public var browserPairingDefaultsSuiteName: String? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Thozha Preview", isDirectory: true).standardizedFileURL
        guard root.standardizedFileURL != base else { return nil }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in root.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "\(Self.bundleID).browser-profile.\(String(hash, radix: 16))"
    }

    public var browserPairingDefaults: UserDefaults {
        guard let suite = browserPairingDefaultsSuiteName,
              let defaults = UserDefaults(suiteName: suite) else { return .standard }
        return defaults
    }

    public func file(_ name: String) -> URL { root.appendingPathComponent(name) }
}

/// Atomic, owner-only JSON persistence for one Codable document.
public final class JSONStore<Value: Codable>: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    // A fallback value after an unsuccessful read is not a valid replacement
    // for the user's data. Keep the store read-only until explicitly reloaded.
    private var readFailure: String?
    private var failure: String?

    /// Posted asynchronously on failure or recovery. Read PersistenceHealth
    /// for current redacted messages; dispatch to the main actor for UI work.
    public static var persistenceFailureNotification: Notification.Name {
        PersistenceHealth.changeNotification
    }
    public var lastFailure: String? { lock.lock(); defer { lock.unlock() }; return failure }

    public init(url: URL) { self.url = url }

    public func load(default value: @autoclosure () -> Value) -> Value {
        lock.lock()
        do {
            let data = try Data(contentsOf: url)
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            let decoded = try dec.decode(Value.self, from: data)
            readFailure = nil; failure = nil
            PersistenceHealth.shared.set(nil, for: url)
            lock.unlock()
            return decoded
        } catch {
            let e = error as NSError
            // A new installation has no document yet; permission errors,
            // directories and malformed content are not equivalent to that.
            if e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError {
                readFailure = nil; failure = nil
                PersistenceHealth.shared.set(nil, for: url)
                lock.unlock()
                return value()
            }
            let message = "Could not read \(url.lastPathComponent). Its existing data has been protected from overwrite."
            readFailure = message; failure = message
            PersistenceHealth.shared.set(message, for: url)
            lock.unlock()
            report(message)
            return value()
        }
    }

    public func save(_ value: Value) throws {
        lock.lock()
        do {
            if let readFailure {
                throw NSError(domain: "ThozhaPersistence", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: readFailure])
            }
            try write(value)
            failure = nil
            PersistenceHealth.shared.set(nil, for: url)
            lock.unlock()
        } catch {
            let message = readFailure ?? "Could not save \(url.lastPathComponent). Recent changes may not persist."
            failure = message
            PersistenceHealth.shared.set(message, for: url)
            lock.unlock()
            report(message)
            throw error
        }
    }

    private func write(_ value: Value) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(value)
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func report(_ message: String) {
        NSLog("Thozha persistence: %@", message)
    }
}

public func newID(_ prefix: String) -> String {
    "\(prefix)_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
}

import Foundation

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

    public func file(_ name: String) -> URL { root.appendingPathComponent(name) }
}

/// Atomic, owner-only JSON persistence for one Codable document.
public final class JSONStore<Value: Codable>: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    public init(url: URL) { self.url = url }

    public func load(default value: @autoclosure () -> Value) -> Value {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return value() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(Value.self, from: data)) ?? value()
    }

    public func save(_ value: Value) throws {
        lock.lock(); defer { lock.unlock() }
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
}

public func newID(_ prefix: String) -> String {
    "\(prefix)_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
}

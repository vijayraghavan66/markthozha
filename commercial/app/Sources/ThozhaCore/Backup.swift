import Foundation
import CryptoKit
import Darwin

/// Portable Preview data snapshots. Credentials, license tokens, task execution
/// checkpoints and arbitrary files are deliberately excluded. Archives contain
/// private plaintext: callers must choose a private location and protect copies.
public enum BackupArchive {
    public static let allowedFiles: Set<String> = ["conversations.json", "memory.json", "setup.json", "skills.json", "routines.json"]
    private static let maxFileBytes = 8 * 1024 * 1024
    private static let maxArchiveBytes = 64 * 1024 * 1024

    public enum Error: Swift.Error, LocalizedError {
        case invalid(String), unsafe(String), io(String)
        public var errorDescription: String? {
            switch self { case .invalid(let m), .unsafe(let m), .io(let m): return m }
        }
    }
    public struct Entry: Codable, Equatable, Sendable {
        public let name: String
        public let data: Data
        public let sha256: String
    }
    public struct Manifest: Codable, Sendable {
        public let format: Int
        public let created: Date
        public let entries: [Entry]
    }
    public struct Summary: Sendable {
        public let created: Date
        public let files: [String]
        public let totalBytes: Int
    }
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }
    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
    private static func validateJSON(_ data: Data, name: String) throws {
        do { _ = try JSONSerialization.jsonObject(with: data) }
        catch { throw Error.invalid("\(name) is not valid JSON.") }
    }
    private static func readRegular(_ url: URL, limit: Int, missingOK: Bool = false) throws -> Data? {
        // Check the opened descriptor, not a pathname that can change between
        // inspection and reading. O_NOFOLLOW refuses final-component symlinks.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if missingOK && errno == ENOENT { return nil }
            throw Error.io("Cannot safely open \(url.lastPathComponent).")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var statbuf = stat()
        guard fstat(fd, &statbuf) == 0, (statbuf.st_mode & S_IFMT) == S_IFREG else {
            throw Error.unsafe("Not a regular file: \(url.lastPathComponent)")
        }
        guard statbuf.st_size >= 0, statbuf.st_size <= limit else { throw Error.invalid("File too large: \(url.lastPathComponent)") }
        var data = Data()
        do {
            while true {
                let chunk = try handle.read(upToCount: min(65_536, limit + 1 - data.count)) ?? Data()
                if chunk.isEmpty { break }
                data.append(chunk)
                guard data.count <= limit else { throw Error.invalid("File too large: \(url.lastPathComponent)") }
            }
        } catch let error as Error { throw error }
        catch { throw Error.io("Cannot read \(url.lastPathComponent).") }
        // A short read or size change during the snapshot must not silently
        // become a valid-looking but incomplete archive entry.
        var after = stat()
        guard fstat(fd, &after) == 0, after.st_size == statbuf.st_size,
              Int64(data.count) == statbuf.st_size else {
            throw Error.io("File changed during backup: \(url.lastPathComponent). Close the app and retry.")
        }
        return data
    }
    /// Writes a new archive only; existing destinations are never replaced.
    @discardableResult
    public static func export(from root: URL, to destination: URL, now: Date = Date()) throws -> Summary {
        var entries: [Entry] = []
        for name in allowedFiles.sorted() {
            let source = root.appendingPathComponent(name, isDirectory: false)
            guard let data = try readRegular(source, limit: maxFileBytes, missingOK: true) else { continue }
            try validateJSON(data, name: name)
            entries.append(Entry(name: name, data: data, sha256: digest(data)))
        }
        guard !entries.isEmpty else { throw Error.invalid("No supported data files found.") }
        let archive = try encoder().encode(Manifest(format: 1, created: now, entries: entries))
        guard archive.count <= maxArchiveBytes else { throw Error.invalid("Backup exceeds size limit.") }
        try writeNew(archive, to: destination)
        return Summary(created: now, files: entries.map(\.name), totalBytes: entries.reduce(0) { $0 + $1.data.count })
    }
    private static func readValidated(_ archive: URL) throws -> Manifest {
        guard let data = try readRegular(archive, limit: maxArchiveBytes),
              let manifest = try? decoder().decode(Manifest.self, from: data), manifest.format == 1,
              !manifest.entries.isEmpty, manifest.entries.count <= allowedFiles.count else { throw Error.invalid("Invalid or unsupported backup format.") }
        var names = Set<String>()
        for e in manifest.entries {
            guard allowedFiles.contains(e.name), names.insert(e.name).inserted, e.data.count <= maxFileBytes,
                  e.sha256 == digest(e.data) else { throw Error.invalid("Backup contains an invalid, duplicate, or damaged entry.") }
            try validateJSON(e.data, name: e.name)
        }
        return manifest
    }
    public static func inspect(_ archive: URL) throws -> Summary {
        let m = try readValidated(archive)
        return Summary(created: m.created, files: m.entries.map(\.name).sorted(), totalBytes: m.entries.reduce(0) { $0 + $1.data.count })
    }
    /// Restores to a new directory only, leaving all existing application data
    /// untouched. Move the reviewed directory into place only while the app is closed.
    @discardableResult
    public static func restore(_ archive: URL, to destination: URL) throws -> Summary {
        let m = try readValidated(archive)
        let parent = destination.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".thozha-restore-\(UUID().uuidString)", isDirectory: true)
        guard mkdir(stage.path, 0o700) == 0 else { throw Error.io("Cannot create private restore staging directory.") }
        defer { try? FileManager.default.removeItem(at: stage) }
        for e in m.entries { try writeNew(e.data, to: stage.appendingPathComponent(e.name)) }
        do { try FileManager.default.moveItem(at: stage, to: destination) }
        catch { throw Error.io("Cannot restore: destination exists or is unavailable.") }
        return Summary(created: m.created, files: m.entries.map(\.name).sorted(), totalBytes: m.entries.reduce(0) { $0 + $1.data.count })
    }
    private static func writeNew(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Error.io("Cannot create \(url.lastPathComponent); it may already exist.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.synchronize(); try handle.close() }
        catch { try? handle.close(); try? FileManager.default.removeItem(at: url); throw Error.io("Cannot write \(url.lastPathComponent).") }
    }
}

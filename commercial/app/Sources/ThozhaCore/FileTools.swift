import Foundation

/// Bounded, symlink-safe filesystem tools for the general assistant.
///
/// Scope is deliberately narrow: ordinary files and folders directly inside
/// the user's Desktop, Documents, Downloads and home folder. Hidden paths,
/// credential files, application bundles, Library, .git and symlinks are
/// refused. Reads and writes are size-bounded and writes are verified by
/// re-reading the exact bytes.
public struct FileToolPolicy: Sendable {
    public var roots: [URL]
    public var maxResults: Int
    public var maxReadBytes: Int
    public var maxWriteBytes: Int
    public var maxScanEntries: Int

    public init(roots: [URL]? = nil, maxResults: Int = 30, maxReadBytes: Int = 256 * 1024,
                maxWriteBytes: Int = 1024 * 1024, maxScanEntries: Int = 5_000) {
        self.roots = roots ?? Self.defaultRoots()
        self.maxResults = maxResults
        self.maxReadBytes = maxReadBytes
        self.maxWriteBytes = maxWriteBytes
        self.maxScanEntries = maxScanEntries
    }

    public static func defaultRoots() -> [URL] {
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0, isDirectory: true) } + [home]
    }

    static let deniedComponents: Set<String> = [
        "Library", ".git", ".ssh", ".gnupg", ".aws", ".config", ".trash", ".Trash",
        "node_modules", "Applications", "System", "private", "Volumes", "Pods",
        "DerivedData", "build", ".build",
    ]

    static let deniedExtensions: Set<String> = ["pem", "key", "p12", "pfx", "kdbx", "keychain", "mobileprovision"]
    static let deniedNameFragments = ["credential", "secret", "token", "password", "apikey", "api_key", "auth_key", "id_rsa", "id_ed25519", ".env"]

    public enum FileToolError: Error, Equatable, CustomStringConvertible {
        case outsideScope(String)
        case hiddenOrSensitive(String)
        case symlink(String)
        case missing(String)
        case notDirectory(String)
        case tooLarge(Int)
        case notText
        case exists(String)
        case io(String)
        case invalid(String)

        public var description: String {
            switch self {
            case .outsideScope(let p): "“\(p)” is outside the allowed Desktop, Documents, Downloads and home folders"
            case .hiddenOrSensitive(let p): "“\(p)” is hidden or a credential/application path and is not accessible to this tool"
            case .symlink(let p): "“\(p)” is a symbolic link; it is not followed"
            case .missing(let p): "“\(p)” does not exist"
            case .notDirectory(let p): "“\(p)” is not a folder"
            case .tooLarge(let n): "the file is larger than the \(n / 1024) KB limit for this tool"
            case .notText: "the file is not readable UTF-8 text (binary or an unsupported format)"
            case .exists(let p): "“\(p)” already exists; pass overwrite=true only if replacing it is intended"
            case .io(let m): "filesystem error: \(m)"
            case .invalid(let m): "invalid request: \(m)"
            }
        }
    }

    public func authorize(_ raw: String, forWriting: Bool = false) throws -> URL {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s != "null" else { throw FileToolError.invalid("path is empty") }
        if s.hasPrefix("~/") { s = NSHomeDirectory() + String(s.dropFirst(1)) }
        else if !s.hasPrefix("/") { s = NSHomeDirectory() + "/" + s }
        let url = URL(fileURLWithPath: (s as NSString).expandingTildeInPath).standardizedFileURL
        let path = url.path
        guard let matchedRoot = roots.map({ $0.standardizedFileURL }).first(where: { root in
            let r = root.path
            return path == r || path.hasPrefix(r + "/")
        }) else { throw FileToolError.outsideScope(raw) }
        let rootComps = matchedRoot.pathComponents.filter { $0 != "/" }
        let comps = url.pathComponents.filter { $0 != "/" }
        let relComps = Array(comps.dropFirst(rootComps.count))
        for c in relComps where c.hasPrefix(".") { throw FileToolError.hiddenOrSensitive(raw) }
        for c in relComps where Self.deniedComponents.contains(c) { throw FileToolError.hiddenOrSensitive(raw) }
        if Self.deniedExtensions.contains(url.pathExtension.lowercased()) { throw FileToolError.hiddenOrSensitive(raw) }
        let lower = url.lastPathComponent.lowercased()
        if Self.deniedNameFragments.contains(where: { lower.contains($0) }) { throw FileToolError.hiddenOrSensitive(raw) }
        // Refuse a symlink at any existing component within the root rather than
        // relying on path string checks (a link could escape the roots).
        var probe = matchedRoot
        for c in relComps {
            probe.appendPathComponent(c)
            // attributesOfItem does not follow links, so this also catches a *dangling* symlink,
            // which `fileExists` (link-following) reported as absent and let a write escape the root.
            if let attrs = try? FileManager.default.attributesOfItem(atPath: probe.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink { throw FileToolError.symlink(probe.path) }
        }
        if forWriting {
            let parent = url.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: parent.path) else { throw FileToolError.missing(parent.path) }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
                throw FileToolError.notDirectory(parent.path)
            }
        }
        // Final shared-core check: canonical resolution (incl. dangling links and firmlinks)
        // must still land inside the permitted roots.
        var probe2 = matchedRoot
        for c in relComps {
            probe2.appendPathComponent(c)
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: probe2.path)) != nil { throw FileToolError.symlink(probe2.path) }
        }
        if case .failure = SharedCore.confine(url.path, roots: roots) { throw FileToolError.outsideScope(raw) }
        return url
    }

    public func find(query: String) -> AgentToolResult {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else {
            return AgentToolResult(status: .failed, summary: "Type at least two characters to search for.")
        }
        let needle = q.lowercased()
        var results: [[String: Any]] = []
        var scanned = 0
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .fileSizeKey, .contentModificationDateKey]
        for root in roots {
            guard scanned < maxScanEntries, results.count < maxResults else { break }
            let rootCompsCount = root.standardizedFileURL.pathComponents.filter { $0 != "/" }.count
            guard let e = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                scanned += 1
                if scanned >= maxScanEntries { break }
                let relComps = Set(u.standardizedFileURL.pathComponents.filter { $0 != "/" }.dropFirst(rootCompsCount))
                if !relComps.isDisjoint(with: Self.deniedComponents) { e.skipDescendants(); continue }
                if u.pathExtension.lowercased() == "app" { e.skipDescendants(); continue }
                let name = u.lastPathComponent
                guard name.lowercased().contains(needle) else { continue }
                let v = try? u.resourceValues(forKeys: Set(keys))
                var row: [String: Any] = [
                    "path": (u.path as NSString).abbreviatingWithTildeInPath,
                    "name": name,
                    "kind": (v?.isDirectory == true) ? "folder" : "file",
                ]
                if let s = v?.fileSize { row["bytes"] = s }
                if let d = v?.contentModificationDate { row["modified"] = ISO8601DateFormatter().string(from: d) }
                results.append(row)
                if results.count >= maxResults { break }
            }
        }
        let summary = results.isEmpty ? "No file or folder matching “\(q)” was found in the allowed folders."
            : "Found \(results.count) match\(results.count == 1 ? "" : "es") for “\(q)”."
        return AgentToolResult(status: results.isEmpty ? .notFound : .ok, summary: summary, verified: true,
                               data: ["results": results, "scanned": scanned])
    }

    public func info(path raw: String) -> AgentToolResult {
        do {
            let u = try authorize(raw)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isReadableKey]
            let v = try u.resourceValues(forKeys: keys)
            var d: [String: Any] = ["path": (u.path as NSString).abbreviatingWithTildeInPath,
                                    "name": u.lastPathComponent,
                                    "kind": v.isDirectory == true ? "folder" : "file",
                                    "readable": v.isReadable ?? false]
            if let s = v.fileSize { d["bytes"] = s }
            if let m = v.contentModificationDate { d["modified"] = ISO8601DateFormatter().string(from: m) }
            return AgentToolResult(status: .ok, summary: "\(u.lastPathComponent) is a \(v.isDirectory == true ? "folder" : "file").",
                                   verified: true, data: d)
        } catch { return Self.failure(error) }
    }

    public func read(path raw: String) -> AgentToolResult {
        do {
            let u = try authorize(raw)
            guard let root = anchorRoot(for: u) else { throw FileToolError.outsideScope(raw) }
            // Opened through a no-follow fd chain: a component swapped for a symlink after
            // `authorize` fails here instead of escaping the root (check-to-use race).
            let r: (data: Data, size: Int, isDirectory: Bool)
            do { r = try AnchoredFS.read(u, root: root, limit: maxReadBytes) }
            catch let f as AnchoredFS.Failure { throw Self.anchoredError(f, raw: raw, path: u.path) }
            guard !r.isDirectory else { throw FileToolError.invalid("that is a folder; use files find or info") }
            let size = r.size
            guard size <= maxReadBytes else { throw FileToolError.tooLarge(maxReadBytes) }
            let data = r.data
            guard !data.contains(0) else { throw FileToolError.notText }
            guard let text = String(data: data, encoding: .utf8) else { throw FileToolError.notText }
            return AgentToolResult(status: .ok, summary: "Read \(text.count) characters from \(u.lastPathComponent).",
                                   verified: true, data: ["path": (u.path as NSString).abbreviatingWithTildeInPath,
                                                          "text": String(text.prefix(maxReadBytes)), "bytes": size])
        } catch { return Self.failure(error) }
    }

    public func write(path raw: String, text: String, overwrite: Bool) -> AgentToolResult {
        do {
            guard !text.isEmpty else { throw FileToolError.invalid("text is empty") }
            let u = try authorize(raw, forWriting: true)
            guard let root = anchorRoot(for: u) else { throw FileToolError.outsideScope(raw) }
            let bytes = Data(text.utf8)
            guard bytes.count <= maxWriteBytes else { throw FileToolError.tooLarge(maxWriteBytes) }
            // Existence check and create are one atomic rename (RENAME_EXCL when !overwrite) inside a
            // parent pinned by no-follow fds, so neither can be raced with a symlink or a new file.
            let existing: Bool
            do { existing = try AnchoredFS.write(bytes, to: u, root: root, overwrite: overwrite) }
            catch let f as AnchoredFS.Failure { throw Self.anchoredError(f, raw: raw, path: u.path) }
            let back: Data
            do { back = try AnchoredFS.read(u, root: root, limit: maxWriteBytes).data }
            catch let f as AnchoredFS.Failure { throw Self.anchoredError(f, raw: raw, path: u.path) }
            guard back == bytes else {
                return AgentToolResult(status: .unverified, summary: "Wrote \(u.lastPathComponent), but it could not be re-read with identical bytes.",
                                       data: ["path": (u.path as NSString).abbreviatingWithTildeInPath])
            }
            return AgentToolResult(status: .ok, summary: "\(existing ? "Replaced" : "Created") \(u.lastPathComponent) (\(bytes.count) bytes); exact bytes verified.",
                                   verified: true, data: ["path": (u.path as NSString).abbreviatingWithTildeInPath, "bytes": bytes.count])
        } catch { return Self.failure(error) }
    }

    public func makeDirectory(path raw: String) -> AgentToolResult {
        do {
            let u = try authorize(raw, forWriting: true)
            guard let root = anchorRoot(for: u) else { throw FileToolError.outsideScope(raw) }
            let created: Bool
            do { created = try AnchoredFS.makeDirectory(u, root: root) }
            catch let f as AnchoredFS.Failure { throw Self.anchoredError(f, raw: raw, path: u.path) }
            if !created { return AgentToolResult(status: .ok, summary: "\(u.lastPathComponent) already exists as a folder.", verified: true) }
            return AgentToolResult(status: .ok, summary: "Created folder \(u.lastPathComponent); verified.", verified: true,
                                   data: ["path": (u.path as NSString).abbreviatingWithTildeInPath])
        } catch { return Self.failure(error) }
    }

    public func execute(_ arguments: AgentToolArguments) -> AgentToolResult {
        guard let action = arguments.string("action") else {
            return AgentToolResult(status: .failed, summary: "files needs an action.")
        }
        do {
            switch action {
            case "find":
                return find(query: try arguments.requiredString("query"))
            case "info":
                return info(path: try arguments.requiredString("path"))
            case "read":
                return read(path: try arguments.requiredString("path"))
            case "write":
                return write(path: try arguments.requiredString("path"), text: try arguments.requiredString("text"),
                             overwrite: arguments.bool("overwrite") ?? false)
            case "mkdir":
                return makeDirectory(path: try arguments.requiredString("path"))
            default:
                throw AgentToolArgumentError.unknownAction(action)
            }
        } catch let e as AgentToolArgumentError {
            return AgentToolResult(status: .failed, summary: e.description)
        } catch let e as FileToolError {
            let status: AgentToolStatus
            switch e {
            case .outsideScope, .hiddenOrSensitive, .symlink: status = .refused
            default: status = .failed
            }
            return AgentToolResult(status: status, summary: e.description)
        } catch {
            return AgentToolResult(status: .failed, summary: "Filesystem error: \(error.localizedDescription)")
        }
    }

    static func failure(_ error: Error) -> AgentToolResult {
        if let e = error as? FileToolError {
            let status: AgentToolStatus
            switch e {
            case .outsideScope, .hiddenOrSensitive, .symlink, .exists: status = .refused
            case .missing: status = .notFound
            default: status = .failed
            }
            return AgentToolResult(status: status, summary: e.description)
        }
        return AgentToolResult(status: .failed, summary: "Filesystem error: \(error.localizedDescription)")
    }
}

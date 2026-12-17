import Foundation

/// A typed completion check for explicit exact-content save objectives. It reads
/// only a destination resolved from the user's request and confined to the home
/// or temporary roots.
public struct ExactFileProofRequest: Codable, Equatable, Sendable {
    public var path: String
    public var expectedText: String

    public init(path: String, expectedText: String) { self.path = path; self.expectedText = expectedText }

    public static func parse(_ objective: String) -> ExactFileProofRequest? {
        let ns = objective as NSString
        let range = NSRange(location: 0, length: ns.length)
        let isSaveObjective = objective.range(of: #"\b(save|write|export|create)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        let exactPatterns = [
            #"(?i)\bcontaining exactly\s+[“‘\"']([^”’\"']+)[”’\"']"#,
            #"(?i)\bwith exactly\s+[“‘\"']([^”’\"']+)[”’\"']"#,
            #"(?i)\bexactly\s+(?:the\s+)?(?:text|contents?)\s*[:=]\s*[“‘\"']([^”’\"']+)[”’\"']"#
        ]
        guard let expectedMatch = exactPatterns.lazy.compactMap({ try? NSRegularExpression(pattern: $0).firstMatch(in: objective, range: range) }).first,
              let expectedRange = Range(expectedMatch.range(at: 1), in: objective), isSaveObjective else { return nil }
        let expected = String(objective[expectedRange])
        guard !expected.isEmpty else { return nil }
        let unresolved = ExactFileProofRequest(path: "", expectedText: expected)

        // Natural destination form: "save it in my Documents folder as report.txt".
        // The folder is an allow-listed home location; the filename is still treated
        // as user data and passed through the same confinement checks as any path.
        let folderPattern = #"(?i)\b(?:save|write|create)\b[^.!?]{0,100}?\b(?:to|in|into|under)\s+(?:my\s+|the\s+)?(Desktop|Documents|Downloads)(?:\s+folder)?\s+(?:as|named|called)\s+(?:“([^”]+)”|‘([^’]+)’|'([^']+)'|"([^"]+)"|([A-Za-z0-9][^\s,;!?]*))"#
        if let match = try? NSRegularExpression(pattern: folderPattern).firstMatch(in: objective, range: range),
           let folderRange = Range(match.range(at: 1), in: objective),
           let nameCapture = (2..<match.numberOfRanges).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
           let nameRange = Range(nameCapture, in: objective) {
            var name = String(objective[nameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = name.last, [".", ":", ")"].contains(String(last)) { name.removeLast() }
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else { return unresolved }
            let folder = String(objective[folderRange])
            guard let path = resolveDestination("~/\(folder)/\(name)") else { return unresolved }
            return ExactFileProofRequest(path: path, expectedText: expected)
        }

        // Explicit destinations may be absolute, home-relative, or relative to a
        // standard home folder. Paths containing spaces must be quoted so prose
        // after the destination cannot silently become part of (or truncate) it.
        let pathPattern = #"(?i)\b(?:save|write|export|create)(?:\s+it)?\s+(?:to|in|into|under)\s+(?:“([^”]+)”|‘([^’]+)’|'([^']+)'|"([^"]+)"|(~/[^\s,;]+)|(\$HOME/[^\s,;]+)|(/[^\s,;]+)|([A-Za-z0-9][^\s,;]*))"#
        // "create" alone (no save/write/export and no destination) is not a file-save objective.
        let hasSaveVerb = objective.range(of: #"\b(save|write|export)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard let pathMatch = try? NSRegularExpression(pattern: pathPattern).firstMatch(in: objective, range: range),
              let pathCapture = (1..<pathMatch.numberOfRanges).first(where: { pathMatch.range(at: $0).location != NSNotFound }) else { return hasSaveVerb ? unresolved : nil }
        let pathRange = pathMatch.range(at: pathCapture)
        var rawPath = ns.substring(with: pathRange)
        while let last = rawPath.last, [",", ";", ":", ")", "!", "?", "."].contains(String(last)) { rawPath.removeLast() }
        guard !rawPath.isEmpty else { return unresolved }

        let tailStart = pathRange.location + pathRange.length
        var tailText = ns.substring(from: tailStart).trimmingCharacters(in: .whitespacesAndNewlines)
        if pathCapture <= 4, !tailText.isEmpty { tailText.removeFirst() } // closing quote belongs to the destination syntax
        let tail = tailText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let followsDestination = tail.isEmpty || tail.hasPrefix(",") || tail.hasPrefix(";") || tail.hasPrefix(".")
            || ["containing exactly", "with exactly", "and ", "then ", "independently ", "while "].contains { tail.hasPrefix($0) }
        guard followsDestination, let path = resolveDestination(rawPath) else { return unresolved }
        return ExactFileProofRequest(path: path, expectedText: expected)
    }

    /// Normalize syntactic path forms, then ask the portable shared-core resolver
    /// to reject traversal and symlink escapes. Existing symlink aliases are rejected
    /// rather than silently changing the requested destination.
    private static func resolveDestination(_ raw: String) -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("~") { path = (path as NSString).expandingTildeInPath }
        if path.hasPrefix("$HOME/") { path = home.appendingPathComponent(String(path.dropFirst(6))).path }
        if !path.hasPrefix("/") { path = home.appendingPathComponent(path).path }
        // macOS system aliases (/tmp, /var -> /private/...) are normalized, not treated as user symlinks.
        for alias in ["/tmp", "/var"] where path == alias || path.hasPrefix(alias + "/") { path = "/private" + path; break }
        let candidate = URL(fileURLWithPath: path).standardizedFileURL
        let roots = [home, URL(fileURLWithPath: "/private/tmp", isDirectory: true), fm.temporaryDirectory]
        guard case .success(let confined) = SharedCore.confine(candidate.path, roots: roots), confined.standardizedFileURL.path == candidate.path else { return nil }
        return candidate.path
    }

    public struct Evidence: Codable, Equatable, Sendable {
        public var pathMatches: Bool
        public var contentMatches: Bool
        public var exactMatch: Bool { pathMatches && contentMatches }
    }

    public func verify(fileManager: FileManager = .default) -> Evidence {
        guard path.hasPrefix("/"), !path.contains("\n") else { return .init(pathMatches: false, contentMatches: false) }
        let requested = URL(fileURLWithPath: path).standardizedFileURL
        let resolved = requested.resolvingSymlinksInPath().standardizedFileURL
        let roots = [fileManager.homeDirectoryForCurrentUser,
                     URL(fileURLWithPath: "/private/tmp", isDirectory: true),
                     fileManager.temporaryDirectory]
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path }
        let allowed = roots.contains { root in resolved.path == root || resolved.path.hasPrefix(root.hasSuffix("/") ? root : root + "/") }
        guard allowed, resolved.path == requested.path,
              let values = try? requested.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let attrs = try? fileManager.attributesOfItem(atPath: requested.path),
              let size = attrs[.size] as? NSNumber, size.intValue <= 1_048_576,
              let data = try? Data(contentsOf: requested) else {
            return .init(pathMatches: false, contentMatches: false)
        }
        return .init(pathMatches: true, contentMatches: data == Data(expectedText.utf8))
    }
}

/// File operations through FileManager, confined to the user's home directory, never destructive
/// without the gate's approval (deletion goes to Trash only).
public enum FileStepRunner {
    /// Platform adapter hook for reveal/open (NSWorkspace on macOS, ShellExecute on Windows).
    public typealias Opener = @Sendable (URL, _ reveal: Bool) async -> Bool

    static func resolve(_ p: String) -> URL? {
        let expanded = (p.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        // Shared-core confinement resolves symlinks and `..` before the home-folder check.
        guard case .success(let url) = SharedCore.confine(expanded, roots: [FileManager.default.homeDirectoryForCurrentUser]) else { return nil }
        let blocked = ["/Library/Keychains", "/.ssh", "/.gnupg", "/Library/Application Support/Thozha Preview"]
        return blocked.contains(where: { url.path.contains($0) }) ? nil : url
    }

    /// target forms: "mkdir <path>", "move <src> -> <dst>", "copy <src> -> <dst>", "trash <path>", "reveal <path>", "open <path>"
    public static func run(_ s: PlannedStep, opener: Opener? = nil) async -> Result<String, StepFailure> {
        let fm = FileManager.default
        let t = s.target
        guard let space = t.firstIndex(of: " ") else { return .failure(.init("plan", "File operation needs a verb and path.")) }
        let verb = t[..<space].lowercased(), rest = String(t[t.index(after: space)...])
        let pair = rest.components(separatedBy: " -> ")
        do {
            switch verb {
            case "mkdir":
                guard let u = resolve(rest) else { return .failure(.init("scope", "Path is outside your home folder or protected.")) }
                try fm.createDirectory(at: u, withIntermediateDirectories: true)
                return fm.fileExists(atPath: u.path) ? .success("Created \(u.lastPathComponent)") : .failure(.init("verify", "Folder missing after create."))
            case "move", "copy":
                guard pair.count == 2, let a = resolve(pair[0]), var b = resolve(pair[1]) else { return .failure(.init("scope", "Paths must be inside your home folder.")) }
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: b.path, isDirectory: &isDir), isDir.boolValue { b.appendPathComponent(a.lastPathComponent) }
                guard !fm.fileExists(atPath: b.path) else { return .failure(.init("conflict", "\(b.lastPathComponent) already exists; Thozha will not overwrite it.")) }
                if verb == "move" { try fm.moveItem(at: a, to: b) } else {
                    try fm.copyItem(at: a, to: b)
                    var srcDir: ObjCBool = false
                    if fm.fileExists(atPath: a.path, isDirectory: &srcDir), !srcDir.boolValue,
                       !fm.contentsEqual(atPath: a.path, andPath: b.path) {
                        return .failure(.init("verify", "Copied bytes differ from the source."))
                    }
                }
                return fm.fileExists(atPath: b.path) ? .success("\(verb == "move" ? "Moved" : "Copied") to \(b.path)") : .failure(.init("verify", "Destination missing."))
            case "trash":
                guard let u = resolve(rest) else { return .failure(.init("scope", "Path is outside your home folder or protected.")) }
                try fm.trashItem(at: u, resultingItemURL: nil)
                return fm.fileExists(atPath: u.path) ? .failure(.init("verify", "Item still present.")) : .success("Moved \(u.lastPathComponent) to Trash")
            case "reveal", "open":
                guard let u = resolve(rest), fm.fileExists(atPath: u.path) else { return .failure(.init("missing", "No such file in your home folder.")) }
                guard let opener, await opener(u, verb == "reveal") else { return .failure(.init("unavailable", "This platform cannot \(verb) files here.")) }
                return .success("\(verb == "reveal" ? "Revealed" : "Opened") \(u.lastPathComponent)")
            default: return .failure(.init("plan", "Unsupported file verb \(verb)."))
            }
        } catch { return .failure(.init("io", error.localizedDescription)) }
    }
}

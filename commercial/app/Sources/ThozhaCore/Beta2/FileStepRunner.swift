import Foundation

/// A typed completion check for explicit "save to this exact path with these
/// exact contents" objectives. It reads only the path extracted from the user's
/// request, and only under the home or temporary roots.
public struct ExactFileProofRequest: Codable, Equatable, Sendable {
    public var path: String
    public var expectedText: String

    public init(path: String, expectedText: String) { self.path = path; self.expectedText = expectedText }

    public static func parse(_ objective: String) -> ExactFileProofRequest? {
        let ns = objective as NSString
        let pathPattern = try? NSRegularExpression(pattern: #"(?i)\bsave(?: it)? to\s+(?:“([^”]+)”|'([^']+)'|"([^"]+)"|(\/[^\s,;]+))"#)
        let textPattern = try? NSRegularExpression(pattern: #"(?i)containing exactly\s+[“‘\"']([^”’\"']+)[”’\"']"#)
        let pathMatch = pathPattern?.firstMatch(in: objective, range: NSRange(location: 0, length: ns.length))
        let textMatch = textPattern?.firstMatch(in: objective, range: NSRange(location: 0, length: ns.length))
        let mentionsExactSave = objective.range(of: "save", options: .caseInsensitive) != nil
            && objective.range(of: "containing exactly", options: .caseInsensitive) != nil
        guard let pathMatch, let textMatch, pathMatch.numberOfRanges > 1, textMatch.numberOfRanges > 1 else {
            return mentionsExactSave ? ExactFileProofRequest(path: "", expectedText: "") : nil
        }
        let pathRange = (1..<pathMatch.numberOfRanges).map { pathMatch.range(at: $0) }.first { $0.location != NSNotFound }
        guard let pathRange, let textRange = Range(textMatch.range(at: 1), in: objective) else {
            return ExactFileProofRequest(path: "", expectedText: "")
        }
        let expected = String(objective[textRange])
        var path = ns.substring(with: pathRange)
        while let last = path.last, [",", ";", ":", ")", "!", "?"].contains(String(last)) { path.removeLast() }
        guard !expected.isEmpty else { return nil }
        if pathMatch.numberOfRanges > 4, pathMatch.range(at: 4).location != NSNotFound {
            let tailStart = pathRange.location + pathRange.length
            let tail = ns.substring(from: tailStart).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let unambiguous = tail.isEmpty || tail.hasPrefix(",") || tail.hasPrefix(".") || tail.hasPrefix(";")
                || ["and ", "then ", "independently ", "while "].contains { tail.hasPrefix($0) }
            if !unambiguous { return ExactFileProofRequest(path: "", expectedText: expected) }
        }
        return ExactFileProofRequest(path: URL(fileURLWithPath: path).standardizedFileURL.path, expectedText: expected)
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

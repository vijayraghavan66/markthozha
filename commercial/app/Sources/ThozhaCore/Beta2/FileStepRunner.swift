import Foundation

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
                if verb == "move" { try fm.moveItem(at: a, to: b) } else { try fm.copyItem(at: a, to: b) }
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

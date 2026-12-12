import Foundation

/// Native known-folder resolution (no screen capture, no model call).
/// Looks only at direct children of a named standard location (Desktop, Documents,
/// Downloads, home …). Never recurses through the home directory and never lists
/// the contents of the folder being opened.
public enum FolderResolver {
    public enum Result: Equatable, Sendable {
        case found(String)
        case missing(searched: [String])
        case ambiguous([String])
    }

    static let parents: [String: String] = [
        "desktop": "Desktop", "documents": "Documents", "downloads": "Downloads",
        "pictures": "Pictures", "music": "Music", "movies": "Movies", "home": "", "home folder": "",
    ]
    /// Searched when the user names no parent, in this order.
    static let defaultParents = ["Desktop", "Documents", "Downloads", ""]

    /// "open the folder named X on my Desktop", "open X folder in downloads", "open the X folder",
    /// "open folder X". Returns nil when the text is not a named-folder request.
    public static func parseNamed(_ text: String) -> (name: String, parent: String?)? {
        let opener = #"^(?:open|show me|show|go to|take me to|bring up|reveal)\s+"#
        let parent = #"(?:\s+(?:on|in|from|inside|under)\s+(?:my |the )?(desktop|documents|downloads|pictures|music|movies|home(?: folder)?))?"#
        let quoted = #"[\"“‘']?(.+?)[\"”’']?"#
        let patterns = [
            opener + #"(?:the |my )?(?:folder|directory)\s+(?:named|called)\s+"# + quoted + parent + "$",
            opener + #"(?:the |my )?(?:folder|directory)\s+"# + quoted + parent + "$",
            opener + #"(?:the |my )?"# + quoted + #"\s+(?:folder|directory)"# + parent + "$",
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
                  let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let nr = Range(m.range(at: 1), in: text) else { continue }
            let name = String(text[nr]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.count <= 120, !name.contains("/"), name != ".", name != "..",
                  parents[name.lowercased()] == nil else { continue }
            let par = Range(m.range(at: 2), in: text).map { String(text[$0]).lowercased() }
            return (name, par)
        }
        return nil
    }

    /// Resolves `name` among direct children of the parent(s). Case-insensitive and
    /// Unicode-normalised; symlinks are resolved and must still point at a directory.
    public static func resolve(name: String, parent: String?, home: String = NSHomeDirectory(),
                               fm: FileManager = .default) -> Result {
        let dirs: [String] = parent.flatMap { parents[$0] }.map { [$0] } ?? defaultParents
        let want = normalise(name)
        var hits: [String] = [], searched: [String] = []
        for d in dirs {
            let base = d.isEmpty ? home : home + "/" + d
            searched.append(d.isEmpty ? "home" : d)
            // Compare names of direct children only (one directory read, names only).
            guard let kids = try? fm.contentsOfDirectory(atPath: base) else { continue }
            for k in kids where !k.hasPrefix(".") && normalise(k) == want {
                let p = base + "/" + k
                if isDirectory(p, fm) { hits.append(p) }
            }
        }
        let unique = Array(NSOrderedSet(array: hits.map { ($0 as NSString).resolvingSymlinksInPath })) as? [String] ?? hits
        switch unique.count {
        case 0: return .missing(searched: searched)
        case 1: return .found(hits[0])
        default: return .ambiguous(hits)
        }
    }

    static func normalise(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.lowercased()
            .replacingOccurrences(of: #"[\s_]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
    static func isDirectory(_ p: String, _ fm: FileManager) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue   // follows symlinks
    }
}

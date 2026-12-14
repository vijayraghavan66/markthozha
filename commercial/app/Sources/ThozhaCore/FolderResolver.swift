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
    public static func parseNamed(_ raw: String) -> (name: String, parent: String?)? {
        let text = stripDescriptors(raw)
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
            guard validName(name) else { continue }
            let par = Range(m.range(at: 2), in: text).map { String(text[$0]).lowercased() }
            return (name, par)
        }
        return parseTanglishOrTamil(text)
    }

    /// Descriptive language around a folder name is not part of the name:
    /// "open the folder named X visible on my desktop", "open X that's on the desktop",
    /// "open the X folder which I can see on the desktop", "open X folder right there on desktop".
    static let descriptor = #"(?:\s*,)?\s+(?:(?:that|which)(?:'s|’s| is)?\s+)?(?:(?:currently|right now|now|just)\s+)?(?:visible|shown|showing|displayed|sitting|located|lying|kept|placed|right there|over there|there|(?:that|which)?\s*(?:i|you) can see|i see)(?=\s+(?:on|in|from|inside|under)\b|\s*$)"#
    static func stripDescriptors(_ text: String) -> String {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        t = t.replacingOccurrences(of: descriptor, with: "", options: [.regularExpression, .caseInsensitive])
        // "that is on my desktop" / "which is in Documents" → "on my desktop"
        t = t.replacingOccurrences(of: #"\s+(?:that|which)(?:'s|’s| is)\s+(?=(?:on|in|inside|under)\s)"#, with: " ", options: [.regularExpression, .caseInsensitive])
        return t
    }

    /// Relative names may be nested ("projects/site"); every component must be a plain name.
    static func validName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 120, !name.hasPrefix("/"), parents[name.lowercased()] == nil else { return false }
        let comps = name.split(separator: "/", omittingEmptySubsequences: false)
        return comps.count <= 4 && comps.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// Tanglish: "Desktop la X folder open pannu", "X folder-a open pannu", "X folder thira(nga)".
    /// Tamil: "டெஸ்க்டாப்பில் X ஃபோல்டரைத் திற" / "X கோப்புறையைத் திற".
    static func parseTanglishOrTamil(_ text: String) -> (name: String, parent: String?)? {
        let parentMap: [String: String] = [
            "desktop": "desktop", "டெஸ்க்டாப்": "desktop", "documents": "documents", "downloads": "downloads",
            "டவுன்லோட்ஸ்": "downloads", "டாக்குமெண்ட்ஸ்": "documents", "home": "home",
        ]
        let parentRx = #"^(?:(?:en|ennoda|my)\s+)?(desktop|documents|downloads|home|டெஸ்க்டாப்|டவுன்லோட்ஸ்|டாக்குமெண்ட்ஸ்)(?:\s*(?:\s*(?:la|le|il)|\S*))?\s+"#
        let folderWord = #"(?:(?:folder|directory)(?:\s*-?\s*(?:a|ah|ai))?|(?:ஃபோல்டர|போல்டர|கோப்புற)\S*)"#
        let verb = #"\s*(?:open\s*(?:pannu|pannunga|pannuga|panni\s*vidu|pannudu)?|thira(?:nga|ngal)?|திற(?:ங்க|க்கவும்)?|ஓபன்\s*பண்ணு)\s*[.!]?$"#
        let rx = "(?:" + parentRx + ")?" + #"[\"“‘']?(.+?)[\"”’']?\s*"# + folderWord + verb
        guard let re = try? NSRegularExpression(pattern: "^" + rx, options: .caseInsensitive),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let nr = Range(m.range(at: 2), in: text) else { return nil }
        let name = String(text[nr]).trimmingCharacters(in: .whitespaces)
        guard validName(name) else { return nil }
        let par = Range(m.range(at: 1), in: text).flatMap { parentMap[String(text[$0]).lowercased()] }
        return (name, par)
    }

    /// Resolves `name` among direct children of the parent(s). Case-insensitive and
    /// Unicode-normalised; symlinks are resolved and must still point at a directory.
    public static func resolve(name: String, parent: String?, home: String = NSHomeDirectory(),
                               fm: FileManager = .default) -> Result {
        let dirs: [String] = parent.flatMap { parents[$0] }.map { [$0] } ?? defaultParents
        // Nested relative path: resolve the first component, then walk exact children (no search).
        let comps = name.split(separator: "/").map(String.init)
        if comps.count > 1 {
            switch resolve(name: comps[0], parent: parent, home: home, fm: fm) {
            case .found(let root):
                var cur = root
                for c in comps.dropFirst() {
                    guard let kids = try? fm.contentsOfDirectory(atPath: cur),
                          let k = kids.first(where: { normalise($0) == normalise(c) }),
                          isDirectory(cur + "/" + k, fm) else {
                        return .missing(searched: dirs.map { $0.isEmpty ? "home" : $0 })
                    }
                    cur += "/" + k
                }
                // Confinement: the resolved path must remain under the user's home.
                let real = (cur as NSString).resolvingSymlinksInPath
                guard real.hasPrefix((home as NSString).resolvingSymlinksInPath + "/") else {
                    return .missing(searched: dirs.map { $0.isEmpty ? "home" : $0 })
                }
                return .found(cur)
            case let other: return other
            }
        }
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
        if hits.isEmpty {
            // Second tier: separator-insensitive ("client data" ↔ "client-data" ↔ "client_data").
            let loose = looseKey(name)
            for d in dirs where !loose.isEmpty {
                let base = d.isEmpty ? home : home + "/" + d
                guard let kids = try? fm.contentsOfDirectory(atPath: base) else { continue }
                for k in kids where !k.hasPrefix(".") && looseKey(k) == loose {
                    let p = base + "/" + k
                    if isDirectory(p, fm) { hits.append(p) }
                }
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
    static func looseKey(_ s: String) -> String {
        normalise(s).replacingOccurrences(of: #"[\s\-_.]+"#, with: "", options: .regularExpression)
    }
    static func isDirectory(_ p: String, _ fm: FileManager) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue   // follows symlinks
    }
}

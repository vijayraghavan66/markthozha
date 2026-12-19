import Foundation

/// Pure policy and planning for comprehensive browser interaction. No WebKit here, so every rule is fixture-testable.
/// Order of preference: structured DOM interaction, then native WebKit input, then authorized visual (coordinate) input.
public enum BrowserInteraction {
    public enum Kind: String, CaseIterable, Sendable {
        case click, doubleClick = "double_click", rightClick = "right_click", hover, drag
        case key, shortcut
        case selectOption = "select_option", setChecked = "set_checked", slider, fill, richText = "rich_text"
        case upload, media, dialog, focus, scrollTo = "scroll_to", submit

        /// Safe to repeat: running it twice leaves the page in the same state.
        public var idempotent: Bool {
            switch self {
            case .hover, .focus, .scrollTo, .selectOption, .setChecked, .slider, .fill, .richText, .media, .dialog: return true
            case .click, .doubleClick, .rightClick, .drag, .key, .shortcut, .upload, .submit: return false
            }
        }
        public var needsElement: Bool {
            switch self {
            case .key, .shortcut, .dialog, .media: return false      // act on the focused element / page / media element
            default: return true
            }
        }
        /// Writes into a field, so the sensitive-field guard applies.
        public var writes: Bool {
            switch self {
            case .selectOption, .setChecked, .slider, .fill, .richText, .upload: return true
            default: return false
            }
        }
    }

    public struct Failure: Error, Sendable, CustomStringConvertible, ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
        public let message: String
        public init(_ m: String) { message = m }
        public init(stringLiteral v: String) { message = v }
        public var description: String { message }
    }
    public enum Strategy: String, Sendable { case dom, native, visual }

    // MARK: Key chords

    public struct Chord: Equatable, Sendable {
        public let key: String            // DOM `key` value: "a", "Enter", "ArrowDown", ...
        public let mods: [String]         // sorted subset of alt, ctrl, meta, shift
        public var printable: Bool { key.count == 1 && !mods.contains("ctrl") && !mods.contains("meta") }
    }
    static let named: [String: String] = [
        "enter": "Enter", "return": "Enter", "tab": "Tab", "esc": "Escape", "escape": "Escape", "space": " ", "spacebar": " ",
        "backspace": "Backspace", "delete": "Delete", "del": "Delete", "up": "ArrowUp", "down": "ArrowDown", "left": "ArrowLeft", "right": "ArrowRight",
        "arrowup": "ArrowUp", "arrowdown": "ArrowDown", "arrowleft": "ArrowLeft", "arrowright": "ArrowRight",
        "home": "Home", "end": "End", "pageup": "PageUp", "pagedown": "PageDown",
    ]
    static let modNames: [String: String] = [
        "cmd": "meta", "command": "meta", "meta": "meta", "super": "meta", "ctrl": "ctrl", "control": "ctrl",
        "alt": "alt", "option": "alt", "opt": "alt", "shift": "shift",
    ]
    /// "cmd+shift+a", "Control+Enter", "ArrowDown", "F5", "a". Returns nil for anything unrecognised.
    public static func parseChord(_ raw: String) -> Chord? {
        var raw = raw.trimmingCharacters(in: .whitespaces); var plus = false
        if raw == "+" || raw.hasSuffix("++") { plus = true; raw = String(raw.dropLast()) }   // "ctrl++" is ctrl and the plus key
        var parts = raw.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        if plus { parts[parts.count - 1] = parts.last == "" ? "+" : parts.last! + "+"; if parts.last == "+", parts.count > 1, parts[parts.count - 2] == "" { parts.removeLast(2); parts.append("+") } }
        guard let last = parts.last, parts.count <= 5 else { return nil }
        var mods = Set<String>()
        for p in parts.dropLast() { guard let m = modNames[p.lowercased()] else { return nil }; mods.insert(m) }
        var key: String
        if last == "+" { key = "+" }
        else if let n = named[last.lowercased()] { key = n }
        else if last.count == 1 { key = last }
        else if last.lowercased().hasPrefix("f"), let n = Int(last.dropFirst()), (1...12).contains(n) { key = "F\(n)" }
        else { return nil }
        if key.count == 1, mods.contains("shift"), key.lowercased() != key.uppercased() { key = key.uppercased() }
        return Chord(key: key, mods: mods.sorted())
    }

    // MARK: Spec

    public struct Spec: @unchecked Sendable {
        public var kind: Kind
        public var element: String?
        public var index: Int?             // legacy numeric index (background agent tabs)
        public var target: String?         // drag destination element id
        public var chord: Chord?
        public var value: String?
        public var number: Double?
        public var checked: Bool?
        public var paths: [String] = []
        public var op: String?
        public var x: Double?, y: Double?  // viewport coordinates from an authorized visual inspection
        public var hasElement: Bool { element != nil || index != nil }
    }

    static let idRx = try! NSRegularExpression(pattern: "^(f[a-z0-9]{1,8}\\.)?e[0-9]{1,7}$")
    public static func validID(_ s: String) -> Bool { idRx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    public static let mediaOps: Set<String> = ["play", "pause", "toggle", "seek", "seek_by", "volume", "mute", "unmute", "rate", "fullscreen", "exit_fullscreen", "loop", "status"]
    public static let richOps: Set<String> = ["bold", "italic", "underline", "strikeThrough", "insertUnorderedList", "insertOrderedList", "undo", "redo", "selectAll", "removeFormat"]
    public static let dialogOps: Set<String> = ["accept", "dismiss", "status"]

    public static func parse(_ o: [String: Any]) -> Result<Spec, Failure> {
        guard let ks = (o["kind"] as? String)?.lowercased(), let kind = Kind(rawValue: ks) else {
            return .failure(Failure("kind must be one of: " + Kind.allCases.map(\.rawValue).joined(separator: ", ")))
        }
        var s = Spec(kind: kind)
        if let e = o["element"] as? String, !e.isEmpty {
            let id = e.hasPrefix("#") ? String(e.dropFirst()) : e
            guard validID(id) else { return .failure("element must be a stable id such as e12.") }
            s.element = id
        }
        if let i = o["index"] as? Int, i >= 0, i < 100_000 { s.index = i }
        if let t = o["target"] as? String, !t.isEmpty {
            let id = t.hasPrefix("#") ? String(t.dropFirst()) : t
            guard validID(id) else { return .failure("target must be a stable id such as e12.") }
            s.target = id
        }
        s.value = (o["value"] as? String) ?? (o["text"] as? String)
        if let v = s.value, v.utf8.count > 20_000 { return .failure("value is too long (20,000 bytes max).") }
        s.number = (o["number"] as? Double) ?? (o["number"] as? Int).map(Double.init)
        s.checked = o["checked"] as? Bool
        s.op = (o["op"] as? String)?.lowercased()
        if let p = o["paths"] as? [String] { s.paths = p } else if let p = o["path"] as? String { s.paths = [p] }
        if let x = (o["x"] as? Double) ?? (o["x"] as? Int).map(Double.init), let y = (o["y"] as? Double) ?? (o["y"] as? Int).map(Double.init) {
            guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < 20_000, y < 20_000 else { return .failure("x/y must be viewport coordinates.") }
            s.x = x; s.y = y
        }
        if kind.needsElement, !s.hasElement, s.x == nil { return .failure("\(ks) needs element (a stable id from the page context).") }
        switch kind {
        case .key, .shortcut:
            guard let k = (o["keys"] as? String) ?? (o["key"] as? String) ?? s.value, let c = parseChord(k) else { return .failure("keys must look like Enter, Tab, ArrowDown, cmd+a or ctrl+shift+k.") }
            s.chord = c
        case .drag: if s.target == nil { return .failure("drag needs target (destination element id).") }
        case .selectOption, .fill, .richText:
            if kind == .richText, let op = s.op, s.value == nil {
                guard richOps.contains(where: { $0.lowercased() == op }) else { return .failure("Unknown rich-text op.") }
            } else if s.value == nil { return .failure("\(ks) needs value.") }
        case .setChecked: if s.checked == nil { s.checked = true }
        case .slider: if s.number == nil { return .failure("slider needs number.") }
        case .upload: if s.paths.isEmpty { return .failure("upload needs path (a file the user authorized).") }
        case .media:
            guard let op = s.op, mediaOps.contains(op) else { return .failure(Failure("media op must be one of: " + mediaOps.sorted().joined(separator: ", "))) }
            if ["seek", "seek_by", "volume", "rate"].contains(op), s.number == nil { return .failure("media \(op) needs number.") }
            if op == "volume", let n = s.number, !(0...1).contains(n) { return .failure("volume must be between 0 and 1.") }
            if op == "rate", let n = s.number, !(0.25...4).contains(n) { return .failure("rate must be between 0.25 and 4.") }
        case .dialog:
            guard let op = s.op, dialogOps.contains(op) else { return .failure("dialog op must be accept, dismiss or status.") }
        default: break
        }
        return .success(s)
    }

    /// The ordered methods to try. Visual needs coordinates, which only exist after an authorized visual inspection.
    public static func ladder(_ k: Kind, hasCoordinates: Bool) -> [Strategy] {
        switch k {
        case .click, .doubleClick, .hover: return hasCoordinates ? [.dom, .native, .visual] : [.dom, .native]
        case .rightClick: return hasCoordinates ? [.dom, .visual] : [.dom]
        case .shortcut: return [.native, .dom]
        case .drag, .key, .fill, .setChecked, .richText, .upload, .media: return [.dom, .native]
        case .slider, .selectOption, .submit, .focus, .scrollTo: return [.dom]
        case .dialog: return [.native]
        }
    }

    // MARK: Consequential actions

    public static let consequentialWords = ["buy", "purchase", "pay", "place order", "checkout", "delete", "remove", "send", "submit", "confirm", "sign out", "log out", "unsubscribe", "transfer", "post", "publish"]
    public static let consequentialHref = ["checkout", "/pay", "purchase", "order", "delete", "remove", "logout", "signout", "unsubscribe", "transfer", "confirm", "/send"]
    public static func isConsequential(label: String, href: String = "", action: String = "") -> Bool {
        let l = label.lowercased(), t = (href + " " + action).lowercased()
        return consequentialWords.contains { l.contains($0) } || consequentialHref.contains { t.contains($0) }
    }
    /// A confirm()/beforeunload text that reads as destructive needs the user's approval before the assistant accepts it.
    public static func dialogNeedsApproval(_ message: String) -> Bool {
        isConsequential(label: message)
    }
    /// Uploads always need approval: they move a local file to a website.
    public static func needsApproval(_ k: Kind) -> Bool { k == .upload }

    // MARK: Upload authorization

    public struct UploadFile: Sendable { public let url: URL; public let name: String; public let size: Int; public let mime: String }
    static let blockedComponents: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".config", "library", "keychains", ".git", ".docker", ".npm", ".netrc"]
    static let blockedNames = ["id_rsa", "id_ed25519", "id_ecdsa", ".env", "api_keys", "credentials", "passwd", "shadow", "secrets", "keychain", ".netrc", "token"]
    static let blockedExt: Set<String> = ["pem", "key", "p12", "pfx", "keychain", "keychain-db", "kdbx", "ovpn"]
    public static let maxUploadBytes = 20_000_000, maxUploadFiles = 10

    /// Only ordinary, user-owned files under the home folder (or /tmp-style user paths passed in `extraRoots`) are uploadable.
    /// Credentials, key material and system/app-support locations are refused regardless of approval.
    public static func authorizeUploads(_ paths: [String], home: String = NSHomeDirectory(), extraRoots: [String] = []) -> Result<[UploadFile], Failure> {
        guard !paths.isEmpty, paths.count <= maxUploadFiles else { return .failure("Between 1 and \(maxUploadFiles) files can be uploaded at once.") }
        let fm = FileManager.default
        let roots = ([home] + extraRoots).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        var out: [UploadFile] = [], total = 0
        for p in paths {
            let expanded = (p as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return .failure("Use an absolute path for uploads.") }
            let u = URL(fileURLWithPath: expanded).resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: u.path, isDirectory: &isDir), !isDir.boolValue else { return .failure("\(u.lastPathComponent) is not a file that exists.") }
            guard roots.contains(where: { u.path == $0 || u.path.hasPrefix($0 + "/") }) else { return .failure("Only files in your home folder can be uploaded.") }
            let rel = roots.first(where: { u.path.hasPrefix($0 + "/") }).map { String(u.path.dropFirst($0.count + 1)) } ?? u.path
            let comps = rel.lowercased().split(separator: "/").map(String.init)
            if comps.dropLast().contains(where: { blockedComponents.contains($0) }) { return .failure("That location holds credentials or app data and is never uploaded.") }
            let name = u.lastPathComponent.lowercased()
            if name.hasPrefix(".") || blockedNames.contains(where: { name.contains($0) }) || blockedExt.contains(u.pathExtension.lowercased()) {
                return .failure("\(u.lastPathComponent) looks like a credential or key file and is never uploaded.")
            }
            let size = ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int) ?? 0
            total += size
            guard size > 0, size <= maxUploadBytes, total <= maxUploadBytes else { return .failure("Uploads are limited to \(maxUploadBytes / 1_000_000) MB in total and files must not be empty.") }
            out.append(UploadFile(url: u, name: u.lastPathComponent, size: size, mime: mime(u.pathExtension)))
        }
        return .success(out)
    }
    static func mime(_ ext: String) -> String {
        ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "pdf": "application/pdf",
         "txt": "text/plain", "csv": "text/csv", "json": "application/json", "mp4": "video/mp4", "mov": "video/quicktime", "mp3": "audio/mpeg",
         "doc": "application/msword", "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
         "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "zip": "application/zip"][ext.lowercased()] ?? "application/octet-stream"
    }

    // MARK: Strategy runner (execution, alternative methods, verification)

    public enum Step: Sendable {
        case done(readback: Bool?)     // executed; readback true/false when the page itself confirmed the resulting state
        case failed(String)            // could not execute with this method: try the next one
        case blocked(String)           // security/state refusal: never try another method
    }
    public struct Attempt: Sendable { public let strategy: Strategy; public let result: String }
    public struct Outcome: Sendable {
        public let status: String      // verified | unverified | failed | blocked
        public let strategy: Strategy?
        public let attempts: [Attempt]
        public let note: String
        public var dictionary: [String: Any] {
            var d: [String: Any] = ["status": status, "attempts": attempts.map { "\($0.strategy.rawValue): \($0.result)" }]
            if let strategy { d["method"] = strategy.rawValue }
            if !note.isEmpty { d["note"] = note }
            return d
        }
    }

    /// Preserve the real effect state when a stop arrives after page execution has begun.
    /// A verified effect is still success; an executed but unverified effect is uncertain;
    /// only a step with no dispatched effect may be reported as cancelled.
    public static func report(_ outcome: Outcome, afterCancellation: Bool) -> [String: Any] {
        guard afterCancellation else { return outcome.dictionary }
        var result = outcome.dictionary
        switch outcome.status {
        case "verified":
            result["status"] = "ok"
            result["cancellation"] = "too_late"
            result["note"] = "The action was verified before the stop request arrived. It completed; check the page before repeating."
        case "unverified":
            result["status"] = "outcome_uncertain"
            result["cancellation"] = "after_dispatch"
            result["note"] = "The action was dispatched but its effect was not confirmed before the stop request. Check the page before retrying."
        default:
            result["status"] = "cancelled"
            result["note"] = "Stopped before a page effect was confirmed."
        }
        return result
    }

    /// Runs the methods in order. A method that did not execute falls through to the next. A method that executed but whose
    /// effect could not be confirmed falls through only if repeating cannot do harm (idempotent, or a non-consequential click).
    /// Human takeover rule: the user is in control when their last trusted gesture on this tab is recent and
    /// clearly after the assistant's own last dispatch (so the assistant's own native events never count).
    public static func userHasControl(lastUser: Date?, userTab: String?, tab: String, agentAt: Date, now: Date) -> Bool {
        guard let u = lastUser, userTab == tab else { return false }
        return now.timeIntervalSince(u) < 1.5 && u.timeIntervalSince(agentAt) > 0.3
    }

    public static func run(kind: Kind, strategies: [Strategy], consequential: Bool,
                           execute: (Strategy) async -> Step, verify: (Strategy) async -> Bool) async -> Outcome {
        var attempts: [Attempt] = []
        let retryUnverified = kind.idempotent || (!consequential && [.click, .doubleClick, .rightClick, .hover].contains(kind))
        for s in strategies {
            switch await execute(s) {
            case .blocked(let why):
                attempts.append(Attempt(strategy: s, result: "blocked"))
                return Outcome(status: "blocked", strategy: s, attempts: attempts, note: why)
            case .failed(let why):
                attempts.append(Attempt(strategy: s, result: "not executed: \(why)"))
            case .done(let readback):
                let ok: Bool
                if let readback { ok = readback } else { ok = await verify(s) }
                if ok {
                    attempts.append(Attempt(strategy: s, result: "verified"))
                    return Outcome(status: "verified", strategy: s, attempts: attempts, note: "")
                }
                attempts.append(Attempt(strategy: s, result: "no confirmed effect"))
                if !retryUnverified {
                    return Outcome(status: "unverified", strategy: s, attempts: attempts,
                                   note: "The action ran but no effect was confirmed. It was not repeated because repeating could act twice; re-read the page context first.")
                }
            }
        }
        let executed = attempts.contains { $0.result == "no confirmed effect" }
        return Outcome(status: executed ? "unverified" : "failed", strategy: nil, attempts: attempts,
                       note: executed ? "Every available method ran without a confirmed effect. Re-read the page context, then try a different element or ask the user."
                                     : "No supported method could perform this. Re-read the page context; use action=look if the control is only visual.")
    }
}

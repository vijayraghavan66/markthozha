import AppKit
import ThozhaCore

/// Real `StepExecutor` for the Beta 2 loop. Semantic engines go through the existing, verified
/// `ComputerToolService`; the visual engine grounds on a fresh frame, validates coordinates and
/// posts input with Freefall's event planner. No engine acts without a gate pass.
public struct NativeStepExecutor: StepExecutor {
    let tools: ComputerToolService
    let grounders: @Sendable () -> [VisualGrounder]
    let owner: String
    let browser: (@Sendable (PlannedStep) async -> Result<String, StepFailure>)?

    public init(owner: String, tools: ComputerToolService = .init(), grounders: @escaping @Sendable () -> [VisualGrounder],
                browser: (@Sendable (PlannedStep) async -> Result<String, StepFailure>)? = nil) {
        self.owner = owner; self.tools = tools; self.grounders = grounders; self.browser = browser
    }

    public func observe(app: String?) async -> WorldState {
        let r = await tools.execute(AgentToolArguments(["action": "observe", "app": app ?? ""]))
        let els = (r.data["elements"] as? [[String: Any]] ?? []).prefix(90).map { e -> String in
            "\(e["role"] ?? "") “\(e["label"] ?? "")”\((e["value"] as? String).map { " = \($0.prefix(60))" } ?? "")"
        }
        var summary = r.status == .ok ? els.joined(separator: "\n") : "Observation unavailable: \(r.summary)"
        // OCR complements AX for canvas/web/Electron content with thin trees.
        if els.count < 8, let (frame, image) = try? await Beta2Screen.capture(), let lines = try? Beta2Screen.ocr(image, mapping: frame.mapping) {
            summary += "\nOCR text:\n" + lines.prefix(80).map(\.text).joined(separator: "\n")
        }
        let digest = Int(r.data["observation_digest"] as? String ?? "") ?? summary.hashValue
        return WorldState(frontApp: r.app ?? app ?? NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                          windowTitle: r.window ?? "", summary: summary, signature: digest)
    }

    public func execute(_ step: PlannedStep, engine: ExecutionEngine, pass: ExecutionGate.GatePass) async -> Result<String, StepFailure> {
        guard pass.engine == engine else { return .failure(.init("gate", "Gate pass does not match engine.")) }
        guard let kind = StepIntent.Kind(rawValue: step.intent) else { return .failure(.init("plan", "Unknown intent.")) }
        switch engine {
        case .accessibility: return await accessibility(kind, step)
        case .directAPI: return await direct(kind, step)
        case .browserCompanion, .browserNative:
            guard let browser else { return .failure(.init("unavailable", "Browser engine not attached.")) }
            return await browser(step)
        case .visual: return await visual(kind, step)
        default: return .failure(.init("unsupported", "\(engine.rawValue) does not execute desktop steps here."))
        }
    }

    func tool(_ args: [String: Any]) async -> Result<String, StepFailure> {
        let r = await tools.execute(AgentToolArguments(args))
        return r.status.isFailure ? .failure(.init(r.status.rawValue, r.summary)) : .success(r.summary)
    }

    func accessibility(_ kind: StepIntent.Kind, _ s: PlannedStep) async -> Result<String, StepFailure> {
        let app: Any = s.app ?? ""
        switch kind {
        case .locateAndActivate: return await tool(["action": "click", "app": app, "target": s.target])
        case .enterText: return await tool(["action": "type", "app": app, "target": s.target, "text": s.text ?? "", "replace": true])
        case .menuCommand: return await tool(["action": "menu", "app": app, "path": s.target])
        case .scroll: return await tool(["action": "scroll", "app": app, "direction": s.target.isEmpty ? "down" : s.target])
        case .keyboardShortcut: return await tool(["action": "key", "app": app, "keys": s.target])
        case .windowManagement:
            if s.target.lowercased().hasPrefix("open ") || s.target.isEmpty { return await tool(["action": "open_app", "app": app]) }
            return await tool(["action": "focus_window", "app": app, "title": s.target])
        case .readState: return await tool(["action": "observe", "app": app])
        case .drag:
            let parts = s.target.components(separatedBy: " -> ")
            guard parts.count == 2 else { return .failure(.init("plan", "Drag target must be “source -> destination”.")) }
            return await tool(["action": "drag", "app": app, "from": parts[0], "to": parts[1]])
        default: return .failure(.init("unsupported", "Accessibility cannot do \(kind.rawValue)."))
        }
    }

    func direct(_ kind: StepIntent.Kind, _ s: PlannedStep) async -> Result<String, StepFailure> {
        switch kind {
        case .navigateWeb:
            guard let url = URL(string: s.target), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return .failure(.init("plan", "Only http(s) URLs can be opened directly."))
            }
            return await MainActor.run { NSWorkspace.shared.open(url) } ? .success("Opened \(url.host ?? "")") : .failure(.init("open", "macOS refused to open the URL."))
        case .windowManagement:
            return await tool(["action": "open_app", "app": s.app ?? s.target])
        case .fileOperation:
            return FileStepRunner.run(s)
        case .readState:
            return await tool(["action": "observe", "app": s.app ?? ""])
        default: return .failure(.init("unsupported", "Direct API cannot do \(kind.rawValue)."))
        }
    }

    func visual(_ kind: StepIntent.Kind, _ s: PlannedStep) async -> Result<String, StepFailure> {
        if let app = s.app, let denial = ObservationPolicy.controlDenial(app) { return .failure(.init("permission", denial)) }
        guard await InputLease.shared.acquire(owner, timeout: 20) else {
            return .failure(.init("busy", "Another agent or the user is using the mouse and keyboard."))
        }
        defer { InputLease.shared.release(owner) }
        let poster = CGEventPoster()
        var held = HeldState()
        func post(_ cmd: InputCommand, _ m: Mapping?) throws { for e in try EventPlanner.plan(cmd, mapping: m, held: &held) { try poster.post(e, to: .system) } }
        do {
            if kind == .keyboardShortcut {
                guard let keys = Keys.parseCombo(s.target) else { return .failure(.init("plan", "Unknown key combination \(s.target).")) }
                try post(.press(keys: keys), nil); return .success("Pressed \(s.target)")
            }
            if kind == .enterText && s.target.isEmpty { try post(.type(text: s.text ?? ""), nil); return .success("Typed text") }
            let (frame, _) = try await Beta2Screen.capture()
            var lastProblem = "no grounder available"
            for g in grounders() {
                let t = try await g.ground(s.target, in: frame)
                // Re-check the live screen right before acting.
                let live = try? await Beta2Screen.capture(display: frame.mapping.display)
                if let p = CoordinateValidator.validate(t, frame: frame, displays: Displays.all(), liveSignature: live?.0.contentSignature) {
                    lastProblem = "\(g.name): \(p)"; continue
                }
                guard let shot = frame.mapping.toShot(t.point.x, t.point.y) else { lastProblem = "off display"; continue }
                switch kind {
                case .locateAndActivate: try post(.click(x: shot.x, y: shot.y, button: .left, count: 1), frame.mapping)
                case .enterText:
                    try post(.click(x: shot.x, y: shot.y, button: .left, count: 1), frame.mapping)
                    try post(.press(keys: ["cmd", "a"]), nil); try post(.type(text: s.text ?? ""), nil)
                case .scroll: try post(.scroll(x: shot.x, y: shot.y, dx: 0, dy: 400), frame.mapping)
                case .drag:
                    let parts = s.target.components(separatedBy: " -> ")
                    guard parts.count == 2 else { return .failure(.init("plan", "Drag target must be “source -> destination”.")) }
                    let dest = try await g.ground(parts[1], in: frame)
                    guard dest.found, let d = frame.mapping.toShot(dest.point.x, dest.point.y) else { lastProblem = "drop target not found"; continue }
                    try post(.drag(x1: shot.x, y1: shot.y, x2: d.x, y2: d.y), frame.mapping)
                default: return .failure(.init("unsupported", "Visual engine cannot do \(kind.rawValue)."))
                }
                return .success("Visual \(kind.rawValue) on “\(s.target)” via \(g.name)")
            }
            return .failure(.init("grounding", lastProblem))
        } catch {
            for e in EventPlanner.releaseAll(&held) { try? poster.post(e, to: .system) }
            return .failure(.init("visual", "\(error)"))
        }
    }
}

/// File operations through FileManager, confined to the user's home directory, never destructive
/// without the gate's approval (deletion goes to Trash only).
public enum FileStepRunner {
    static func resolve(_ p: String) -> URL? {
        let expanded = (p.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        guard url.path == home || url.path.hasPrefix(home + "/") else { return nil }
        let blocked = ["/Library/Keychains", "/.ssh", "/.gnupg", "/Library/Application Support/Thozha Preview"]
        return blocked.contains(where: { url.path.contains($0) }) ? nil : url
    }

    /// target forms: "mkdir <path>", "move <src> -> <dst>", "copy <src> -> <dst>", "trash <path>", "reveal <path>", "open <path>"
    public static func run(_ s: PlannedStep) -> Result<String, StepFailure> {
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
                if verb == "reveal" { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { NSWorkspace.shared.open(u) }
                return .success("\(verb == "reveal" ? "Revealed" : "Opened") \(u.lastPathComponent)")
            default: return .failure(.init("plan", "Unsupported file verb \(verb)."))
            }
        } catch { return .failure(.init("io", error.localizedDescription)) }
    }
}

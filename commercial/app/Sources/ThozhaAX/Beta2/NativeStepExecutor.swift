import AppKit
import ThozhaCore

/// Real `StepExecutor` for the Beta 2 loop. Semantic engines go through the existing, verified
/// `ComputerToolService`; the visual engine grounds on a fresh frame, validates coordinates and
/// posts input with Freefall's event planner. No engine acts without a gate pass.
public struct NativeStepExecutor: StepExecutor {
    let tools: ComputerToolService
    let grounders: @Sendable () -> [VisualGrounder]
    let owner: String
    public typealias Delegate = @Sendable (PlannedStep) async -> Result<String, StepFailure>
    let browser: Delegate?
    /// Codex/coding delegation (app-owned: workspace authorization + independent verification).
    let codex: Delegate?
    let mcp: MCPRegistry?
    let shell: ShellRunner

    public init(owner: String, tools: ComputerToolService = .init(), grounders: @escaping @Sendable () -> [VisualGrounder],
                browser: Delegate? = nil, codex: Delegate? = nil, mcp: MCPRegistry? = nil, shell: ShellRunner = .init()) {
        self.owner = owner; self.tools = tools; self.grounders = grounders; self.browser = browser
        self.codex = codex; self.mcp = mcp; self.shell = shell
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
        case .browserCompanion:
            guard let browser else { return .failure(.init("unavailable", "The browser companion is not connected.")) }
            return await browser(step)
        case .browserNative:
            // URL-level browser control through the default browser (no DOM access).
            return kind == .navigateWeb ? await direct(kind, step) : .failure(.init("unsupported", "URL-level browser control can only navigate."))
        case .visual: return await visual(kind, step)
        case .shell:
            if kind == .fileOperation { return await FileStepRunner.run(step, opener: MacFileOpener.handler) }
            guard kind == .runCommand else { return .failure(.init("unsupported", "Shell runs commands only.")) }
            return await shell.run(step.target, cwd: step.app.flatMap { $0.hasPrefix("/") || $0.hasPrefix("~") ? ($0 as NSString).expandingTildeInPath : nil }, pass: pass)
        case .mcpTool:
            guard let mcp, step.target.hasPrefix("mcp:") else { return .failure(.init("unsupported", "Not an MCP step.")) }
            let cancelled = MCPCancellationFlag()
            return await withTaskCancellationHandler {
                await Task.detached {
                    mcp.call(target: String(step.target.dropFirst(4)), argumentsJSON: step.text,
                             pass: pass, isCancelled: { cancelled.isCancelled })
                }.value
            } onCancel: {
                cancelled.cancel()
                mcp.cancel(target: step.target)
            }
        case .codex:
            guard let codex else { return .failure(.init("unavailable", "No coding agent is configured.")) }
            return await codex(step)
        default: return .failure(.init("unsupported", "\(engine.rawValue) does not execute desktop steps here."))
        }
    }

    func tool(_ args: [String: Any]) async -> Result<String, StepFailure> {
        let r = await tools.execute(AgentToolArguments(args))
        return Self.mapToolResult(r)
    }

    static func mapToolResult(_ result: AgentToolResult) -> Result<String, StepFailure> {
        switch result.status {
        case .ok: return .success(result.summary)
        case .unverified: return .failure(.init("unverified", result.summary))
        default: return .failure(.init(result.status.rawValue, result.summary))
        }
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
            return await FileStepRunner.run(s, opener: MacFileOpener.handler)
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

/// macOS opener for file reveal/open used by the portable `FileStepRunner`.
public enum MacFileOpener {
    public static let handler: FileStepRunner.Opener = { url, reveal in
        await MainActor.run {
            if reveal { NSWorkspace.shared.activateFileViewerSelecting([url]); return true }
            return NSWorkspace.shared.open(url)
        }
    }
}

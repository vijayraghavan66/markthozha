import Foundation

/// Every way Thozha can carry out a step. The router chooses among these per step.
public enum ExecutionEngine: String, Codable, CaseIterable, Sendable {
    case accessibility      // AX tree, semantic targeting
    case browserCompanion   // paired Chrome/Dia extension (DOM, tab-scoped)
    case browserNative      // AppleScript/URL-level browser control
    case directAPI          // NSWorkspace, FileManager, documented app APIs
    case mcpTool            // user-configured MCP tools
    case shell              // bounded, sandboxed shell commands
    case codex              // Codex / Claude Code delegation
    case visual             // screenshot grounding + synthetic input
    case localModel         // local-only reasoning/grounding

    /// Deterministic semantic engines are preferred over pixel-level ones when they can act.
    public var isSemantic: Bool { [.accessibility, .browserCompanion, .directAPI, .mcpTool].contains(self) }
    /// Engines that drive the real pointer/keyboard and therefore need the foreground input lease.
    public var needsForegroundInput: Bool { self == .visual }
    /// Where this engine sends data, for the privacy boundary.
    public var destination: DataDestination {
        switch self {
        case .codex, .mcpTool: .cloudProvider
        case .localModel: .localhostRuntime
        default: .onDevice
        }
    }
}

/// Strict decoder for commands returned across the Rust C ABI. Unknown values
/// must stop the task instead of silently becoming a different action/engine.
public enum CoreCommandMapping {
    public static func engine(_ raw: String) -> ExecutionEngine? {
        if raw == "directApi" { return .directAPI }
        return ExecutionEngine(rawValue: raw)
    }

    public static func intent(_ raw: String) -> StepIntent.Kind? {
        switch raw {
        case "click": .locateAndActivate
        case "type": .enterText
        case "key": .keyboardShortcut
        case "scroll": .scroll
        case "drag": .drag
        case "menu": .menuCommand
        case "window": .windowManagement
        case "navigate": .navigateWeb
        case "shell", "mcp": .runCommand
        case "file": .fileOperation
        case "code": .codeChange
        case "read", "wait": .readState
        default: nil
        }
    }
}

/// What a step needs to do, independent of engine.
public struct StepIntent: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case locateAndActivate, enterText, readState, navigateWeb, fileOperation, windowManagement,
             menuCommand, scroll, drag, runCommand, codeChange, keyboardShortcut
    }
    public var kind: Kind
    public var app: String?
    public var target: String
    public var isWebPage: Bool
    public var sensitivity: DataSensitivity
    public init(kind: Kind, app: String? = nil, target: String = "", isWebPage: Bool = false,
                sensitivity: DataSensitivity = .personal) {
        self.kind = kind; self.app = app; self.target = target; self.isWebPage = isWebPage; self.sensitivity = sensitivity
    }
}

/// Live state of the environment the router must respect.
public struct EngineEnvironment: Sendable, Equatable {
    public var mode: OperatingMode
    public var accessibilityGranted: Bool
    public var screenRecordingGranted: Bool
    public var browserCompanionConnected: Bool
    public var localRuntimeAvailable: Bool
    public var localGrounderAvailable: Bool
    public var cloudReasoningAvailable: Bool
    public var codexAvailable: Bool
    public var shellAvailable: Bool
    public var mcpToolNames: Set<String>
    /// Free unified memory in GB; local model engines are skipped below their floor.
    public var freeMemoryGB: Double
    public init(mode: OperatingMode, accessibilityGranted: Bool, screenRecordingGranted: Bool,
                browserCompanionConnected: Bool = false, localRuntimeAvailable: Bool = false,
                localGrounderAvailable: Bool = false, cloudReasoningAvailable: Bool = false,
                codexAvailable: Bool = false, shellAvailable: Bool = false,
                mcpToolNames: Set<String> = [], freeMemoryGB: Double = 8) {
        self.mode = mode; self.accessibilityGranted = accessibilityGranted; self.screenRecordingGranted = screenRecordingGranted
        self.browserCompanionConnected = browserCompanionConnected; self.localRuntimeAvailable = localRuntimeAvailable
        self.localGrounderAvailable = localGrounderAvailable; self.cloudReasoningAvailable = cloudReasoningAvailable
        self.codexAvailable = codexAvailable; self.shellAvailable = shellAvailable
        self.mcpToolNames = mcpToolNames; self.freeMemoryGB = freeMemoryGB
    }
}

/// Observed per-engine track record (from `StrategyMemory`), used to adapt ordering.
public struct EngineTrackRecord: Sendable, Equatable {
    public var successes: Int
    public var failures: Int
    public init(successes: Int = 0, failures: Int = 0) { self.successes = successes; self.failures = failures }
    /// Laplace-smoothed success rate.
    public var rate: Double { Double(successes + 1) / Double(successes + failures + 2) }
}

public struct EngineCandidate: Equatable, Sendable {
    public var engine: ExecutionEngine
    public var score: Double
    public var reason: String
}

public enum RoutingDecision: Equatable, Sendable {
    case plan([EngineCandidate])
    case blocked(String)
}

/// Chooses an ordered list of engines for one step by reliability, latency, permissions,
/// privacy and resources. It does not authorize; `ExecutionGate` does that for every engine.
public struct ExecutionRouter: Sendable {
    /// Prior reliability by engine for each intent kind (0…1). Absent = engine cannot do it.
    static let priors: [StepIntent.Kind: [ExecutionEngine: Double]] = [
        .locateAndActivate: [.accessibility: 0.9, .browserCompanion: 0.88, .visual: 0.7, .localModel: 0.55],
        .enterText: [.accessibility: 0.9, .browserCompanion: 0.9, .visual: 0.65],
        .readState: [.accessibility: 0.9, .browserCompanion: 0.9, .directAPI: 0.95, .visual: 0.75, .localModel: 0.6],
        .navigateWeb: [.browserCompanion: 0.92, .browserNative: 0.85, .directAPI: 0.8, .visual: 0.5],
        .fileOperation: [.directAPI: 0.97, .shell: 0.8, .accessibility: 0.6, .visual: 0.4],
        .windowManagement: [.accessibility: 0.92, .directAPI: 0.85, .visual: 0.5],
        .menuCommand: [.accessibility: 0.95, .visual: 0.55],
        .scroll: [.accessibility: 0.75, .browserCompanion: 0.9, .visual: 0.8],
        .drag: [.visual: 0.75, .accessibility: 0.4],
        .runCommand: [.shell: 0.9, .mcpTool: 0.85],
        .codeChange: [.codex: 0.9, .shell: 0.3],
        .keyboardShortcut: [.visual: 0.8, .accessibility: 0.6],
    ]
    /// Typical latency class in seconds, used as a mild tie-breaker.
    static let latency: [ExecutionEngine: Double] = [
        .accessibility: 0.15, .directAPI: 0.05, .browserCompanion: 0.3, .browserNative: 0.5, .mcpTool: 1,
        .shell: 0.5, .visual: 1.2, .localModel: 2.5, .codex: 30,
    ]

    public init() {}

    public func route(_ intent: StepIntent, env: EngineEnvironment,
                      history: [ExecutionEngine: EngineTrackRecord] = [:],
                      exclude: Set<ExecutionEngine> = []) -> RoutingDecision {
        // Scoring lives in the shared core so every platform routes identically.
        SharedCore.route(intent, env: env, history: history, exclude: exclude)
    }

    func unavailable(_ e: ExecutionEngine, intent: StepIntent, env: EngineEnvironment, boundary: PrivacyBoundary) -> String? {
        if !boundary.permits(e.destination, payload: .text) { return "\(env.mode.displayName) mode keeps this step on your Mac." }
        switch e {
        case .accessibility:
            return env.accessibilityGranted ? nil : "Accessibility permission is required."
        case .visual:
            if !env.accessibilityGranted { return "Accessibility permission is required for input." }
            if !env.screenRecordingGranted { return "Screen Recording permission is required for visual grounding." }
            // Visual grounding needs a grounder that the mode allows.
            let cloudGrounding = env.cloudReasoningAvailable && boundary.permits(.cloudProvider, payload: .screenshot)
            if !cloudGrounding && !env.localGrounderAvailable {
                return env.mode == .cloud ? "No visual grounding model is configured." :
                    "\(env.mode.displayName) mode needs a local grounding model (for example Deixis in Ollama)."
            }
            return nil
        case .browserCompanion:
            return env.browserCompanionConnected ? nil : "The browser companion is not connected."
        case .browserNative, .directAPI: return nil
        case .mcpTool: return env.mcpToolNames.isEmpty ? "No MCP tools are configured." : nil
        case .shell:
            if !env.shellAvailable { return "Shell is unavailable because this host has no OS-enforced command sandbox." }
            return intent.sensitivity == .sensitive ? "Shell is not used for sensitive data." : nil
        case .codex: return env.codexAvailable ? nil : "Codex is not configured."
        case .localModel:
            if !env.localRuntimeAvailable { return "No local model runtime is running." }
            return env.freeMemoryGB < 3 ? "Not enough free memory to load a local model." : nil
        }
    }
}

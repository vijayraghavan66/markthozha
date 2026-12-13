import Foundation

/// Stable identifiers for execution providers. The router chooses a capability;
/// it does not execute actions or grant authorization.
public enum CapabilityID: String, Codable, CaseIterable, Sendable {
    case conversation, native, desktop, browserExtension, browserNative, codingAgent, backgroundAgent, taskControl, guidance
}

public enum CapabilityAvailability: Equatable, Sendable {
    case available
    case disconnected
    case permissionUnavailable(String)
    case unsupported(String)
    case requiresApproval(String)
}

public enum DataSensitivity: Int, Codable, Comparable, Sendable {
    case publicData, personal, sensitive
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum CapabilityExecutionClass: String, Codable, Sendable {
    case localFastPath, interactiveReasoning, browserWorker, backgroundProvider, taskControl, userGuidance
}

public enum CapabilityVerification: String, Codable, Sendable {
    case providerResponse, nativePostcondition, independentObservation, independentArtifact, userActionChange, taskState
}

public enum CapabilityFailureBehavior: String, Codable, Sendable {
    case report, boundedRecovery, stopOnPermissionDenial, awaitApproval, preserveTaskState
}

/// Static executor contract, paired with live availability on each descriptor.
public struct CapabilityInformation: Equatable, Sendable {
    public var supportedOperations: Set<String>
    public var authorizationRequirements: Set<String>
    public var executionRequirements: Set<String>
    public var verification: CapabilityVerification
    public var failureBehavior: CapabilityFailureBehavior
    /// Qualitative class only; measured latency remains acceptance evidence.
    public var performanceClass: CapabilityExecutionClass
    public var recoveryOptions: Set<String>

    public init(supportedOperations: Set<String>, authorizationRequirements: Set<String>, executionRequirements: Set<String>,
                verification: CapabilityVerification, failureBehavior: CapabilityFailureBehavior,
                performanceClass: CapabilityExecutionClass, recoveryOptions: Set<String>) {
        self.supportedOperations = supportedOperations; self.authorizationRequirements = authorizationRequirements
        self.executionRequirements = executionRequirements; self.verification = verification
        self.failureBehavior = failureBehavior; self.performanceClass = performanceClass
        self.recoveryOptions = recoveryOptions
    }
}

public enum CapabilityOutcome: Equatable, Sendable {
    case conversational
    case execute(primary: CapabilityID, fallback: [CapabilityID])
    case unavailable(String)
    case permissionRequired(String)
    case approvalRequired(String)
    case unsupported(String)
}

public struct CapabilityRequest: Equatable, Sendable {
    public var route: Route
    public var objective: String
    public var app: String?
    public var operation: String?
    public var sensitivity: DataSensitivity
    /// A deterministic parser may set this after confidently resolving a local
    /// operation. Unknown objectives must leave it false and retain reasoning.
    public var deterministicLocal: Bool
    /// An explicitly named browser-page request may not fall back to native browser UI.
    public var requiresBrowserExtension: Bool
    public init(route: Route, objective: String, app: String? = nil, operation: String? = nil,
                sensitivity: DataSensitivity = .personal, deterministicLocal: Bool = false,
                requiresBrowserExtension: Bool = false) {
        self.route = route; self.objective = objective; self.app = app; self.operation = operation
        self.sensitivity = sensitivity; self.deterministicLocal = deterministicLocal
        self.requiresBrowserExtension = requiresBrowserExtension
    }
}

public struct CapabilityDescriptor: Equatable, Sendable {
    public var id: CapabilityID
    public var routes: Set<Route>
    public var priority: Int
    public var availability: CapabilityAvailability
    /// Highest data sensitivity this capability may receive. The registry must
    /// never broaden this based on model or webpage content.
    public var maximumSensitivity: DataSensitivity
    public var information: CapabilityInformation
    public init(id: CapabilityID, routes: Set<Route>, priority: Int,
                availability: CapabilityAvailability = .available,
                maximumSensitivity: DataSensitivity = .personal,
                information: CapabilityInformation? = nil) {
        self.id = id; self.routes = routes; self.priority = priority
        self.availability = availability; self.maximumSensitivity = maximumSensitivity
        self.information = information ?? Self.standardInformation(for: id)
    }

    private static func standardInformation(for id: CapabilityID) -> CapabilityInformation {
        switch id {
        case .conversation:
            .init(supportedOperations: ["chat", "answer"], authorizationRequirements: [], executionRequirements: ["configured reasoning provider"],
                  verification: .providerResponse, failureBehavior: .report, performanceClass: .interactiveReasoning, recoveryOptions: ["retry after provider recovery"])
        case .native:
            .init(supportedOperations: ["open_app", "open_app_then", "open_folder", "open_url", "open_tab", "new_tab", "search", "history", "close_tab", "tab_switch", "focus_tab"],
                  authorizationRequirements: ["explicit user request", "macOS Automation when required"], executionRequirements: ["deterministic local parser match"],
                  verification: .nativePostcondition, failureBehavior: .report, performanceClass: .localFastPath,
                  recoveryOptions: ["use shared desktop planner when eligible"])
        case .desktop:
            .init(supportedOperations: ["objective_plan", "show", "explain", "verify", "recover"],
                  authorizationRequirements: ["Accessibility", "one-time approval for consequential actions"],
                  executionRequirements: ["configured reasoning provider", "fresh app observation"], verification: .independentObservation,
                  failureBehavior: .boundedRecovery, performanceClass: .interactiveReasoning,
                  recoveryOptions: ["reobserve", "diagnose", "bounded alternative plan"])
        case .browserExtension:
            .init(supportedOperations: ["observe", "click", "fill_non_sensitive", "select", "scroll", "navigate_http", "open_tab_http", "switch_tab_optional"],
                  authorizationRequirements: ["exact extension pairing", "activeTab or per-origin host grant", "optional tabs permission for tab metadata"],
                  executionRequirements: ["recent worker heartbeat", "active tab and fresh document token"], verification: .independentObservation,
                  failureBehavior: .stopOnPermissionDenial, performanceClass: .browserWorker,
                  recoveryOptions: ["reobserve stale document", "pause at command boundary", "cancel worker task"])
        case .browserNative:
            .init(supportedOperations: ["open_url", "search", "back", "forward", "close_tab", "focus_tab", "read_page"],
                  authorizationRequirements: ["explicit user request", "macOS Automation when required"],
                  executionRequirements: ["supported browser app", "configured reasoning provider for page objectives"],
                  verification: .independentObservation, failureBehavior: .boundedRecovery, performanceClass: .interactiveReasoning,
                  recoveryOptions: ["refresh active tab", "reobserve tab state"])
        case .codingAgent:
            .init(supportedOperations: ["inspect", "build", "fix", "feature", "improve"],
                  authorizationRequirements: ["selected project or new workspace", "configured coding backend"],
                  executionRequirements: ["workspace confinement", "verification command"], verification: .independentArtifact,
                  failureBehavior: .preserveTaskState, performanceClass: .backgroundProvider,
                  recoveryOptions: ["bounded repair", "resume from checkpoint", "cancel process group"])
        case .backgroundAgent:
            .init(supportedOperations: ["research", "draft", "compare", "summarize"], authorizationRequirements: ["configured reasoning provider"],
                  executionRequirements: ["durable task record", "bounded worker count"], verification: .independentArtifact,
                  failureBehavior: .preserveTaskState, performanceClass: .backgroundProvider,
                  recoveryOptions: ["resume from checkpoint", "cancel children"])
        case .taskControl:
            .init(supportedOperations: ["status", "preview", "approve", "cancel", "pause", "resume"],
                  authorizationRequirements: ["same-conversation task ownership"], executionRequirements: ["durable task record"],
                  verification: .taskState, failureBehavior: .preserveTaskState, performanceClass: .taskControl,
                  recoveryOptions: ["report interrupted state", "resume eligible checkpoint"])
        case .guidance:
            .init(supportedOperations: ["guide_one_step", "wait_for_user", "reobserve"],
                  authorizationRequirements: ["Accessibility", "configured reasoning provider"], executionRequirements: ["fresh observations", "user performs the step"],
                  verification: .userActionChange, failureBehavior: .stopOnPermissionDenial, performanceClass: .userGuidance,
                  recoveryOptions: ["retarget moved control", "pause without claiming completion"])
        }
    }
}

/// Runtime signals applied to capability descriptors immediately before routing.
/// Keeping this mapping pure makes live availability and fallback policy testable
/// without launching the native UI or opening a provider connection.
public struct CapabilityReadiness: Sendable {
    public var reasoningAvailable: Bool
    public var accessibilityGranted: Bool
    public var browserPaired: Bool
    public var browserConnected: Bool
    public var codingAvailable: Bool
    public var browserName: String?

    public init(reasoningAvailable: Bool, accessibilityGranted: Bool, browserPaired: Bool = false,
                browserConnected: Bool = false, codingAvailable: Bool, browserName: String? = nil) {
        self.reasoningAvailable = reasoningAvailable; self.accessibilityGranted = accessibilityGranted
        self.browserPaired = browserPaired; self.browserConnected = browserConnected
        self.codingAvailable = codingAvailable; self.browserName = browserName
    }

    public func descriptors(for request: CapabilityRequest) -> [CapabilityDescriptor] {
        CapabilityRouter.defaults.map { original in
            var descriptor = original
            switch descriptor.id {
            case .native:
                if [.computer, .browser].contains(request.route) && !request.deterministicLocal {
                    descriptor.availability = .disconnected
                }
            case .desktop:
                if [.computer, .show, .explain].contains(request.route) {
                    if !accessibilityGranted {
                        descriptor.availability = .permissionUnavailable("Accessibility permission is required for this desktop objective.")
                    } else if !reasoningAvailable {
                        descriptor.availability = .unsupported("Gemini reasoning is required for general desktop objectives. Add a Gemini API key in Settings → Conversation.")
                    }
                }
            case .guidance:
                if request.route == .guide {
                    if !accessibilityGranted {
                        descriptor.availability = .permissionUnavailable("Accessibility permission is required for guided desktop help.")
                    } else if !reasoningAvailable {
                        descriptor.availability = .unsupported("Gemini reasoning is required for guided desktop help. Add a Gemini API key in Settings → Conversation.")
                    }
                }
            case .codingAgent:
                if request.route == .coding && (!reasoningAvailable || !codingAvailable) {
                    descriptor.availability = .unsupported("Configure and test a coding engine in Settings before starting a coding task.")
                }
            case .backgroundAgent:
                if request.route == .agents && !reasoningAvailable {
                    descriptor.availability = .unsupported("Gemini reasoning is required for background tasks. Add a Gemini API key in Settings → Conversation.")
                }
            case .browserExtension:
                if request.route == .browser {
                    let name = browserName?.lowercased()
                    let companionSupported = name.map { ["chrome", "google chrome", "dia"].contains($0) } ?? true
                    if !companionSupported {
                        descriptor.availability = .unsupported("The paired companion extension cannot operate this browser.")
                    } else if !reasoningAvailable {
                        descriptor.availability = .unsupported("Gemini reasoning is required for browser tasks. Add a Gemini API key in Settings → Conversation.")
                    } else {
                        descriptor.availability = browserPaired && browserConnected ? .available : .disconnected
                    }
                }
            case .browserNative:
                if request.route == .browser && !request.deterministicLocal && !reasoningAvailable {
                    descriptor.availability = .unsupported("Gemini reasoning is required for browser tasks. Add a Gemini API key in Settings → Conversation.")
                }
            case .conversation, .taskControl: break
            }
            return descriptor
        }
    }
}

/// Unified, deterministic capability selection shared by text and voice callers.
/// Callers provide semantically routed intents; this layer applies availability,
/// privacy and fallback policy consistently.
public struct CapabilityRouter: Sendable {
    private let descriptors: [CapabilityDescriptor]
    public init(_ descriptors: [CapabilityDescriptor] = Self.defaults) {
        self.descriptors = descriptors
    }
    public var capabilities: [CapabilityDescriptor] { descriptors }

    public static let defaults: [CapabilityDescriptor] = [
        .init(id: .conversation, routes: [.chat], priority: 0),
        .init(id: .native, routes: [.computer, .browser], priority: 10),
        .init(id: .desktop, routes: [.computer, .show, .explain], priority: 20),
        .init(id: .browserExtension, routes: [.browser], priority: 0),
        .init(id: .browserNative, routes: [.browser], priority: 10),
        .init(id: .codingAgent, routes: [.coding], priority: 0, maximumSensitivity: .sensitive),
        .init(id: .backgroundAgent, routes: [.agents], priority: 0, maximumSensitivity: .sensitive),
        .init(id: .taskControl, routes: [.task], priority: 0, maximumSensitivity: .sensitive),
        .init(id: .guidance, routes: [.guide], priority: 0)
    ]

    public func select(_ request: CapabilityRequest) -> CapabilityOutcome {
        if request.route == .chat { return .conversational }
        let candidates = descriptors.filter { descriptor in
            guard descriptor.routes.contains(request.route) else { return false }
            guard !request.requiresBrowserExtension || descriptor.id == .browserExtension else { return false }
            guard let operation = request.operation else { return true }
            return descriptor.information.supportedOperations.contains(operation)
        }
            .sorted {
                let left = effectivePriority($0, request: request), right = effectivePriority($1, request: request)
                return left == right ? $0.id.rawValue < $1.id.rawValue : left < right
            }
        guard !candidates.isEmpty else {
            return .unsupported(request.operation.map { "No capability supports the \($0) operation on this route." }
                ?? "No capability handles this request.")
        }

        var fallback: [CapabilityID] = []
        var firstBlock: CapabilityAvailability?
        for capability in candidates {
            guard request.sensitivity <= capability.maximumSensitivity else { continue }
            switch capability.availability {
            case .available:
                return .execute(primary: capability.id, fallback: fallback)
            case .disconnected:
                fallback.append(capability.id)
            case .permissionUnavailable(let message):
                // Do not route around a denied permission with screenshot/input
                // fallback. The user must resolve the permission explicitly.
                return .permissionRequired(message)
            case .unsupported(let message):
                fallback.append(capability.id)
                if firstBlock == nil { firstBlock = .unsupported(message) }
            case .requiresApproval(let message):
                return .approvalRequired(message)
            }
        }
        if let firstBlock {
            switch firstBlock {
            case .permissionUnavailable(let m): return .permissionRequired(m)
            case .requiresApproval(let m): return .approvalRequired(m)
            case .unsupported(let m): return .unsupported(m)
            case .available, .disconnected: break
            }
        }
        return .unavailable("No authorized capability is currently available.")
    }

    private func effectivePriority(_ capability: CapabilityDescriptor, request: CapabilityRequest) -> Int {
        if request.deterministicLocal && capability.id == .native { return capability.priority - 100 }
        if !request.deterministicLocal && request.route == .computer && capability.id == .desktop {
            return capability.priority - 5
        }
        return capability.priority
    }
}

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
    public var sensitivity: DataSensitivity
    /// A deterministic parser may set this after confidently resolving a local
    /// operation. Unknown objectives must leave it false and retain reasoning.
    public var deterministicLocal: Bool
    public init(route: Route, objective: String, app: String? = nil,
                sensitivity: DataSensitivity = .personal, deterministicLocal: Bool = false) {
        self.route = route; self.objective = objective; self.app = app
        self.sensitivity = sensitivity; self.deterministicLocal = deterministicLocal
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
    public init(id: CapabilityID, routes: Set<Route>, priority: Int,
                availability: CapabilityAvailability = .available,
                maximumSensitivity: DataSensitivity = .personal) {
        self.id = id; self.routes = routes; self.priority = priority
        self.availability = availability; self.maximumSensitivity = maximumSensitivity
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
        let candidates = descriptors.filter { $0.routes.contains(request.route) }
            .sorted {
                let left = effectivePriority($0, request: request), right = effectivePriority($1, request: request)
                return left == right ? $0.id.rawValue < $1.id.rawValue : left < right
            }
        guard !candidates.isEmpty else { return .unsupported("No capability handles this request.") }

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

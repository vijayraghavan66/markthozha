import Foundation

/// Beta 2 operating mode. Selected by the user only; never changed by model output.
public enum OperatingMode: String, Codable, CaseIterable, Sendable {
    /// Maximum available intelligence: cloud reasoning, cloud or local grounding.
    case cloud
    /// Cloud reasoning; grounding, OCR and execution stay local.
    case hybrid
    /// No cloud provider may receive any data.
    case offline

    public var displayName: String {
        switch self {
        case .cloud: "Cloud"
        case .hybrid: "Hybrid"
        case .offline: "Offline"
        }
    }

    /// Plain statement of what this mode cannot do, shown in the UI and spoken when relevant.
    public var limitation: String {
        switch self {
        case .cloud: "Screen observations and requests are sent to your configured cloud providers."
        case .hybrid: "Reasoning uses your cloud provider; screenshots are grounded on this Mac and are not uploaded."
        case .offline: "Only local models are used. Complex multi-app objectives may be less reliable, and Gemini Live voice is unavailable."
        }
    }
}

/// Where a piece of work would send data.
public enum DataDestination: String, Codable, Sendable {
    case onDevice, localhostRuntime, cloudProvider
}

/// Kinds of payload, so the boundary can distinguish screenshots from text.
public enum PayloadKind: String, Codable, Sendable {
    case text, screenshot, audio, accessibilityTree, memory
}

/// Enforces the mode's data boundary. Every engine that leaves the process asks this first.
public struct PrivacyBoundary: Sendable, Equatable {
    public var mode: OperatingMode
    public init(mode: OperatingMode) { self.mode = mode }

    public func permits(_ destination: DataDestination, payload: PayloadKind) -> Bool {
        switch destination {
        case .onDevice, .localhostRuntime: return true
        case .cloudProvider:
            switch mode {
            case .offline: return false
            case .hybrid: return payload == .text || payload == .audio || payload == .memory
            case .cloud: return true
            }
        }
    }

    /// Only loopback hosts count as local. Anything else is cloud, whatever the user typed.
    public static func destination(for url: URL) -> DataDestination {
        guard let host = url.host?.lowercased() else { return .cloudProvider }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) ? .localhostRuntime : .cloudProvider
    }
}

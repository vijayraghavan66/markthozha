import Foundation

/// Semantic Pointer presentation mode shared with the bundled overlay protocol.
public enum PointerMode: String, Codable, Sendable {
    case show, guide, explain, execute

    /// JSON protocol values consumed by `commercial/pointer`.
    public var helperKind: String { self == .execute ? "do" : rawValue }
    public var motionMode: String { self == .execute ? "execute" : "guide" }

    public static func requiresEnabledOverlay(for command: String?) -> Bool {
        ["move", "highlight", "guide", "click", "clear"].contains(command ?? "")
    }
}

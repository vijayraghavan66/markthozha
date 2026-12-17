import Foundation

/// One user-facing phase of the voice experience, derived from the real session status.
/// Every surface (main window, floating island, browser) renders the same phase.
public enum VoicePhase: String, Sendable, Equatable, CaseIterable {
    case idle, connecting, listening, thinking, speaking, executing, interrupted, reconnecting, error

    public static func derive(voiceOn: Bool, status: String, error: String?, speaking: Bool,
                              executing: Bool, interruptedRecently: Bool = false) -> VoicePhase {
        if !voiceOn { return error == nil ? .idle : .error }
        let s = status.lowercased()
        if s.hasPrefix("reconnecting") { return .reconnecting }
        if s.hasPrefix("connecting") { return .connecting }
        if error != nil, s.contains("unavailable") || s.contains("permission") { return .error }
        if speaking || s == "speaking" { return .speaking }
        if interruptedRecently { return .interrupted }
        if s == "thinking" { return executing ? .executing : .thinking }
        if executing { return .executing }
        return .listening
    }

    public var label: String {
        switch self {
        case .idle: return "Off"
        case .connecting: return "Connecting…"
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .executing: return "Working"
        case .interrupted: return "Go ahead"
        case .reconnecting: return "Reconnecting…"
        case .error: return "Voice unavailable"
        }
    }

    /// Whether the orb should follow the real microphone/playback level.
    public var levelDriven: Bool { self == .listening || self == .speaking || self == .interrupted }
    /// Whether the phase needs a slow ambient pulse (no audio level to follow).
    public var ambient: Bool { self == .connecting || self == .thinking || self == .executing || self == .reconnecting }
    /// A recoverable failure the UI should offer to retry.
    public var offersRetry: Bool { self == .error || self == .reconnecting }
}

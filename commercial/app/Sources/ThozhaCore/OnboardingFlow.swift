import Foundation

// Pure onboarding decisions used by the production setup views. Nothing here
// performs I/O or assumes success; callers pass real, observed state.

/// How the activation greeting is spoken.
public enum GreetingChannel: String, Equatable, Sendable {
    /// Gemini Live audio: only when inference is allowed and voice is verified/usable.
    case geminiLive
    /// On-device synthesis: offline mode, or cloud voice unavailable. Nothing leaves the Mac.
    case onDevice
    /// No audio: voice disabled, no output device, or the user muted it.
    case silent
}

public struct ActivationGreeting: Equatable, Sendable {
    public let channel: GreetingChannel
    public let text: String

    /// Chooses the channel from real state. A saved but unverified Gemini key never
    /// selects Gemini Live, so a broken provider cannot leave the greeting silent mid-play.
    public static func plan(mode: OperatingMode, voiceEnabled: Bool, geminiAllowed: Bool,
                            geminiLiveVerified: Bool, hasOutputDevice: Bool,
                            assistantName: String, userName: String) -> ActivationGreeting {
        let name = assistantName.trimmingCharacters(in: .whitespaces).isEmpty ? "Thozha" : assistantName
        let user = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        let hello = user.isEmpty ? "Hello." : "Hello, \(user)."
        let text = mode == .offline
            ? "\(hello) I'm \(name). I'm running entirely on this Mac. Just ask when you need me."
            : "\(hello) I'm \(name), and I'm ready. Just ask when you need me."
        guard voiceEnabled, hasOutputDevice else { return .init(channel: .silent, text: text) }
        if mode != .offline, geminiAllowed, geminiLiveVerified { return .init(channel: .geminiLive, text: text) }
        return .init(channel: .onDevice, text: text)
    }
}

/// Permission grouping for the redesigned permissions stage.
public enum OnboardingPermission: String, CaseIterable, Sendable, Identifiable {
    case accessibility, microphone, automation, notifications, screenRecording
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .accessibility: "Use your apps"
        case .microphone: "Hear you"
        case .automation: "Talk to Finder and your browser"
        case .notifications: "Tell you when work is done"
        case .screenRecording: "See what Accessibility can't"
        }
    }
    public var detail: String {
        switch self {
        case .accessibility: "Reads button names and operates apps only when you ask."
        case .microphone: "Only while voice is on. Never in the background."
        case .automation: "Opens tabs, folders and files by name when you ask."
        case .notifications: "A quiet note when background tasks finish."
        case .screenRecording: "App-window help for content that has no labels. Off by default."
        }
    }
    public var symbol: String {
        switch self {
        case .accessibility: "hand.point.up.left"
        case .microphone: "mic"
        case .automation: "gearshape.2"
        case .notifications: "bell"
        case .screenRecording: "rectangle.dashed"
        }
    }
}

public struct PermissionPlan: Equatable, Sendable {
    public let required: [OnboardingPermission]
    public let optional: [OnboardingPermission]
    public let grantedRequired: Int
    public var allRequiredGranted: Bool { grantedRequired == required.count }

    /// Required = needed by the selected capabilities; everything else is optional.
    public static func make(capabilities: Set<SetupCapability>, granted: Set<OnboardingPermission>) -> PermissionPlan {
        var req: [OnboardingPermission] = []
        if capabilities.contains(.computerControl) { req += [.accessibility, .automation] }
        if capabilities.contains(.voice) { req.append(.microphone) }
        if capabilities.contains(.visualHelp) { req.append(.screenRecording) }
        let opt = OnboardingPermission.allCases.filter { !req.contains($0) }
        return .init(required: req, optional: opt, grantedRequired: req.filter(granted.contains).count)
    }
}

/// Local, offline shape check used to offer a one-tap "use the key you just copied".
/// It never claims validity: the key is only marked verified after a real request.
public enum ProviderKeyShape {
    public static func looksLikeGeminiKey(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("AIza"), (35...45).contains(t.count) else { return false }
        return t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// Interactive audio check state for the Voice stage.
public enum AudioCheckPhase: Equatable, Sendable {
    case idle, listening, heard, playing, awaitingConfirmation, confirmed, failed(String)
    public var isDone: Bool { self == .confirmed }
}

public struct AudioCheckProgress: Equatable, Sendable {
    public var micVerified: Bool
    public var speakerConfirmed: Bool
    public var micRequired: Bool
    /// Voice-stage audio is complete only when both real checks passed (or voice is off).
    public var complete: Bool { !micRequired || (micVerified && speakerConfirmed) }
    public init(micVerified: Bool, speakerConfirmed: Bool, micRequired: Bool) {
        self.micVerified = micVerified; self.speakerConfirmed = speakerConfirmed; self.micRequired = micRequired
    }
}

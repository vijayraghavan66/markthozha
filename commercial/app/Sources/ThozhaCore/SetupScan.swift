import Foundation

/// Real first-launch capability detection. The caller fills `SetupEnvironment`
/// only from live system/provider state (Keychain presence, TCC status, CoreAudio
/// devices, a CLI's own login-status command). This type never assumes success:
/// it only decides which onboarding stages are already satisfied and can be
/// skipped, and what is still required versus optional.
public struct SetupEnvironment: Equatable, Sendable {
    public var geminiKeyPresent = false
    /// A real Gemini request succeeded this session *and* the user confirmed the tier.
    public var geminiVerified = false
    public var reasoningReady = false
    public var codexSignedIn = false
    public var accessibilityGranted = false
    public var automationGranted = false
    public var microphoneGranted = false
    public var hasInputDevice = false
    public var hasOutputDevice = false
    public init() {}
}

public enum SetupItemKind: String, Sendable { case required, optional }

public struct SetupScanItem: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let kind: SetupItemKind
    public let ready: Bool
    public let detail: String
}

public enum SetupScan {
    /// Items shown on the welcome scan. Required = needed for the selected capabilities.
    public static func items(_ e: SetupEnvironment, capabilities: Set<SetupCapability>) -> [SetupScanItem] {
        var out: [SetupScanItem] = []
        out.append(.init(id: "gemini", title: "Gemini", kind: capabilities.contains(.conversation) ? .required : .optional,
                         ready: e.geminiVerified,
                         detail: e.geminiVerified ? "Connected and answering" : (e.geminiKeyPresent ? "Key found — needs a quick check" : "Add your own key")))
        out.append(.init(id: "codex", title: "Codex", kind: .optional, ready: e.codexSignedIn || e.reasoningReady,
                         detail: e.codexSignedIn ? "Signed in on this Mac" : (e.reasoningReady ? "Reasoning engine ready" : "Optional — for complex tasks and coding")))
        let control = capabilities.contains(.computerControl)
        out.append(.init(id: "accessibility", title: "Accessibility", kind: control ? .required : .optional,
                         ready: e.accessibilityGranted, detail: e.accessibilityGranted ? "Allowed" : "Lets Thozha operate apps when you ask"))
        let voice = capabilities.contains(.voice)
        let micReady = e.microphoneGranted && e.hasInputDevice
        out.append(.init(id: "microphone", title: "Microphone", kind: voice ? .required : .optional, ready: micReady,
                         detail: !e.hasInputDevice ? "No microphone found" : (e.microphoneGranted ? "Allowed" : "Needed for voice")))
        out.append(.init(id: "speaker", title: "Speaker", kind: voice ? .required : .optional, ready: e.hasOutputDevice,
                         detail: e.hasOutputDevice ? "Output device found" : "No speaker found"))
        return out
    }

    /// Stages whose purpose is already satisfied by real, verified state.
    /// Personalisation, voice choice and checks are never skipped automatically.
    public static func satisfied(_ e: SetupEnvironment, capabilities: Set<SetupCapability>) -> Set<SetupStage> {
        var s: Set<SetupStage> = []
        if e.geminiVerified { s.insert(.conversation) }
        if e.reasoningReady { s.insert(.reasoning); s.insert(.authentication) }
        let needsControl = capabilities.contains(.computerControl)
        let needsMic = capabilities.contains(.voice)
        if (!needsControl || (e.accessibilityGranted && e.automationGranted)) && (!needsMic || e.microphoneGranted) {
            s.insert(.permissions)
        }
        return s
    }

    /// Next stage after `stage`, skipping already-satisfied stages. Never skips `.checks`
    /// or `.done`, so readiness is always re-verified before finishing.
    public static func next(after stage: SetupStage, skipping: Bool, satisfied: Set<SetupStage>,
                            extraSkip: (SetupStage) -> Bool = { _ in false }) -> SetupStage {
        var n = SetupNavigation.next(after: stage, skipping: skipping)
        while n != .checks && n != .done && (satisfied.contains(n) || extraSkip(n)) {
            n = SetupStage(rawValue: n.rawValue + 1) ?? .done
        }
        return n
    }

    /// True when an interrupted setup should offer to resume instead of restarting.
    public static func isResumable(_ s: SetupState) -> Bool { !s.completed && s.stage != .welcome }
}

// MARK: - Readiness, mode routing and activation

public struct ScanReadiness: Equatable, Sendable {
    public let requiredReady: Int
    public let requiredTotal: Int
    public let optionalReady: Int
    public let optionalTotal: Int
    /// 0...1 over required items only; optional items never block or inflate readiness.
    public var fraction: Double { requiredTotal == 0 ? 1 : Double(requiredReady) / Double(requiredTotal) }
    public var allRequiredReady: Bool { requiredReady == requiredTotal }
}

public extension SetupScan {
    static func readiness(_ items: [SetupScanItem]) -> ScanReadiness {
        let req = items.filter { $0.kind == .required }, opt = items.filter { $0.kind == .optional }
        return .init(requiredReady: req.filter(\.ready).count, requiredTotal: req.count,
                     optionalReady: opt.filter(\.ready).count, optionalTotal: opt.count)
    }

    /// Stages that do not apply to an operating mode. Offline never sends data to a
    /// cloud provider, so cloud sign-in stages are irrelevant rather than "satisfied".
    static func notApplicable(mode: OperatingMode) -> Set<SetupStage> {
        mode == .offline ? [.conversation, .reasoning, .authentication] : []
    }

    /// Scan items adjusted for the mode: offline marks cloud providers optional.
    static func items(_ e: SetupEnvironment, capabilities: Set<SetupCapability>, mode: OperatingMode) -> [SetupScanItem] {
        let base = items(e, capabilities: capabilities)
        guard mode == .offline else { return base }
        return base.map { i in
            guard i.id == "gemini" || i.id == "codex" else { return i }
            return SetupScanItem(id: i.id, title: i.title, kind: .optional, ready: i.ready,
                                 detail: i.ready ? i.detail : "Not used in Offline mode")
        }
    }

    /// Activation lines shown at the end of setup, each backed by a real verified fact.
    /// Unverified capabilities are listed honestly as pending, never as online.
    static func activationLines(_ e: SetupEnvironment, capabilities: Set<SetupCapability>, mode: OperatingMode) -> [(text: String, online: Bool)] {
        var out: [(String, Bool)] = []
        if mode != .offline {
            out.append((e.geminiVerified ? "Conversation engine online" : "Conversation engine not connected", e.geminiVerified))
        } else {
            out.append(("Offline mode — nothing leaves this Mac", true))
        }
        if e.codexSignedIn || e.reasoningReady { out.append(("Reasoning engine online", true)) }
        if capabilities.contains(.voice) {
            let ok = e.microphoneGranted && e.hasInputDevice && e.hasOutputDevice
            out.append((ok ? "Voice channel open" : "Voice needs attention", ok))
        }
        if capabilities.contains(.computerControl) {
            out.append((e.accessibilityGranted ? "App control authorized" : "App control not authorized", e.accessibilityGranted))
        }
        return out
    }
}

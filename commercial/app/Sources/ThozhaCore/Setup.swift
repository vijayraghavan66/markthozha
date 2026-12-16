import Foundation

/// Spec F-SETUP. Guided first-launch configuration. Every field is persisted
/// as soon as it changes so an interrupted setup resumes where it stopped.
/// Readiness is never stored: it is always recomputed from real checks.
public enum SetupStage: Int, Codable, CaseIterable, Sendable {
    case welcome, personalize, voice, conversation, reasoning, authentication, permissions, pointer, checks, done
    public var title: String {
        switch self {
        case .welcome: "Welcome"; case .personalize: "You"; case .voice: "Voice"
        case .conversation: "Conversation"; case .reasoning: "Reasoning"; case .authentication: "Sign in"
        case .permissions: "Permissions"; case .pointer: "Pointer"; case .checks: "Checks"; case .done: "Ready"
        }
    }
}

/// Thozha capabilities a user wants configured during setup. Text conversation
/// is a core capability; older profiles gain it automatically. A nil value keeps
/// older setup.json files compatible and uses the recommended set.
public enum SetupCapability: String, Codable, CaseIterable, Identifiable, Sendable {
    case conversation, voice, computerControl, visualHelp, browserIntegration, codingAgent

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .conversation: "Gemini conversation"
        case .voice: "Voice conversation"
        case .computerControl: "Computer control"
        case .visualHelp: "Visual help (Screen Recording)"
        case .browserIntegration: "Browser companion"
        case .codingAgent: "Coding agent"
        }
    }
    public var explanation: String {
        switch self {
        case .conversation: "Gemini key and a verified text response for chat and reasoning."
        case .voice: "Gemini Live, microphone capture and speaker playback. Text chat remains available without voice."
        case .computerControl: "Accessibility and app automation when you ask."
        case .visualHelp: "Optional, app-window-only visual assistance."
        case .browserIntegration: "Pair the browser companion and check its connection."
        case .codingAgent: "Verify the selected API or your own CLI sign-in and sandbox."
        }
    }

    public static let recommended: Set<SetupCapability> = [.conversation, .voice, .computerControl, .browserIntegration, .codingAgent]

    /// Voice, visual help and integrations can be deferred; text conversation is core.
    public var isOptional: Bool {
        self == .voice || self == .visualHelp || self == .browserIntegration || self == .codingAgent
    }
}

public enum SetupCheckID: String, Codable, CaseIterable, Identifiable, Sendable {
    case geminiCredential, geminiInference, geminiLive, microphone, speakerPlayback
    case accessibility, automation, screenRecording, browserCompanion, codingAgent
    public var id: String { rawValue }
}

public enum SetupCheckState: String, Codable, CaseIterable, Sendable {
    case verified, actionRequired, failed, skipped
}

public enum SetupPermissionAction: String, Sendable {
    case none, request, openSettings
}

public enum SetupPermissionRecovery {
    /// A denied TCC request cannot be repeated to show the original prompt; recovery must open System Settings.
    public static func action(granted: Bool, denied: Bool) -> SetupPermissionAction {
        if granted { return .none }
        return denied ? .openSettings : .request
    }
}

/// A transient functional result. Results are intentionally not persisted as
/// readiness; each setup run must re-check permissions and device/provider state.
public struct SetupCheck: Equatable, Sendable, Identifiable {
    public var id: SetupCheckID
    public var capability: SetupCapability
    public var state: SetupCheckState
    public var detail: String
    public var actionTitle: String?

    public init(id: SetupCheckID, capability: SetupCapability, state: SetupCheckState,
                detail: String, actionTitle: String? = nil) {
        self.id = id; self.capability = capability; self.state = state
        self.detail = detail; self.actionTitle = actionTitle
    }
}

public enum SetupReadiness {
    public static func canAutoStartVoice(voiceEnabled: Bool, microphoneGranted: Bool,
                                         microphoneTestVerified: Bool, speakerHeard: Bool) -> Bool {
        voiceEnabled && microphoneGranted && microphoneTestVerified && speakerHeard
    }

    /// Capabilities the user has not explicitly skipped.
    public static func enabling(_ capability: SetupCapability, _ on: Bool, in current: Set<SetupCapability>) -> Set<SetupCapability> {
        var s = current; if on { s.insert(capability) } else { s.remove(capability) }; return s
    }
    /// Checks of enabled capabilities that are not Verified (drives Repair Setup).
    public static func outstanding(enabled: Set<SetupCapability>, checks: [SetupCheck]) -> [SetupCheckID] {
        let byID = checks.reduce(into: [SetupCheckID: SetupCheck]()) { $0[$1.id] = $1 }
        return enabled.flatMap { requiredChecks(for: $0) }.filter { byID[$0]?.state != .verified }
    }
    /// A user may finish only after every enabled capability has a functional
    /// result. Skipped capabilities must be removed from the enabled selection.
    /// Missing results never imply ready.
    public static func canFinish(enabled: Set<SetupCapability>, checks: [SetupCheck], allowNoRequired: Bool = false) -> Bool {
        let required = enabled.filter { !$0.isOptional }
        guard !required.isEmpty else { return allowNoRequired }
        let byID = checks.reduce(into: [SetupCheckID: SetupCheck]()) { $0[$1.id] = $1 }
        return required.allSatisfy { capability in
            requiredChecks(for: capability).allSatisfy { id in
                guard let check = byID[id] else { return false }
                return check.state == .verified
            }
        }
    }

    public static func requiredChecks(for capability: SetupCapability) -> [SetupCheckID] {
        switch capability {
        case .conversation: [.geminiCredential, .geminiInference]
        case .voice: [.geminiLive, .microphone, .speakerPlayback]
        case .computerControl: [.accessibility, .automation]
        case .visualHelp: [.screenRecording]
        case .browserIntegration: [.browserCompanion]
        case .codingAgent: [.codingAgent]
        }
    }
}

/// Chooses the next automatic onboarding check. Only checks in `safe` whose
/// state is `actionRequired` *and* have a runnable test (an action title other
/// than a permission request/pairing step) are picked; each is tried at most
/// once per run so failures surface instead of looping.
public enum SetupAutoVerification {
    /// Only functional tests are automatic; permission prompts, pairing, key
    /// entry and engine choice always wait for the user.
    public static func isRunnable(_ check: SetupCheck) -> Bool {
        guard check.state == .actionRequired, let t = check.actionTitle else { return false }
        return t.hasPrefix("Test") || t.hasPrefix("Verify coding") || t == "Retry"
    }
    public static func next(checks: [SetupCheck], attempted: Set<SetupCheckID>, safe: [SetupCheckID]) -> SetupCheckID? {
        for id in safe where !attempted.contains(id) {
            if let c = checks.first(where: { $0.id == id }), isRunnable(c) { return id }
        }
        return nil
    }
}

/// Customer-safe onboarding navigation. Services remain optional at first launch;
/// users can complete setup and grant permissions before connecting a provider.
public enum SetupNavigation {
    public static func skipLabel(stage: SetupStage, hasGeminiKey: Bool, hasPrimary: Bool, reasoningReady: Bool) -> String? {
        switch stage {
        case .conversation where !hasGeminiKey: "Set up Gemini later"
        case .reasoning where !hasPrimary && hasGeminiKey: "Skip — continue with Gemini"
        case .reasoning where !reasoningReady: "Set up reasoning later"
        case .authentication where !reasoningReady: "Skip coding setup"
        case .pointer: "Skip demo"
        default: nil
        }
    }

    public static func next(after stage: SetupStage, skipping: Bool) -> SetupStage {
        if stage == .reasoning && skipping { return .permissions }
        return SetupStage(rawValue: stage.rawValue + 1) ?? .done
    }
}

public enum ReasoningVendor: String, Codable, CaseIterable, Sendable { case openai, claude }
public enum AuthMethod: String, Codable, CaseIterable, Sendable { case api, cli }

public struct ReasoningChoice: Codable, Equatable, Sendable {
    public var vendor: ReasoningVendor
    public var method: AuthMethod
    public init(vendor: ReasoningVendor, method: AuthMethod) { self.vendor = vendor; self.method = method }
    /// Keychain account holding this choice's API key.
    public var keyAccount: String { vendor == .openai ? "openai" : "anthropic" }
    public var label: String {
        switch (vendor, method) {
        case (.openai, .api): "OpenAI API"; case (.openai, .cli): "Codex CLI"
        case (.claude, .api): "Anthropic API"; case (.claude, .cli): "Claude Code CLI"
        }
    }
}

public enum SpeakingStyle: String, Codable, CaseIterable, Sendable { case calm, friendly, professional }
public enum SpeechLanguage: String, Codable, CaseIterable, Sendable {
    case auto, english, tamil, tanglish
    public var label: String { self == .auto ? "Automatic" : rawValue.capitalized }
}

public enum ListeningMode: String, Codable, CaseIterable, Sendable {
    case continuous = "continuous"
    case wakeWord = "wake_word"
    case pushToTalk = "push_to_talk"
}

public struct SetupState: Codable, Equatable, Sendable {
    public var stage: SetupStage = .welcome
    public var completed = false
    public var userName = ""
    public var assistantName = "Thozha"
    public var voice = "Puck"
    public var style: SpeakingStyle = .friendly
    public var language: SpeechLanguage = .auto
    public var liveModel = "models/gemini-3.1-flash-live-preview"
    public var conversationSkipped = false
    /// User assertion that this key's project currently has no-charge Free Tier
    /// access. It is not a quota measurement; generation still requires an
    /// explicit test action and the provider may reject exhausted quotas.
    public var geminiFreeTierConfirmed: Bool?
    public var primary: ReasoningChoice?
    public var secondary: ReasoningChoice?
    /// Only when the user explicitly allows it is the secondary used after a primary failure.
    public var allowFallback = false
    /// Allow falling back across compatible Gemini models on the same configured key/Pro quota.
    public var allowGeminiModelFallback: Bool?
    public var micSensitivity = 0.5
    public var listeningMode: ListeningMode?
    public var inputDeviceUID: String?
    public var outputDeviceUID: String?
    /// User-controlled: start Gemini Live listening at launch. Optional so
    /// existing setup.json files (without this key) still decode.
    public var autoListen: Bool?
    /// Tier-2 fast planner. Optional for backward-compatible decoding; nil = off.
    public var fastPlanner: FastPlannerConfig?
    /// nil keeps existing profiles on basic, content-free execution tracing.
    public var executionTraceLevel: ExecutionTraceLevel?
    /// Raw instructions are stored only when this is explicitly enabled.
    public var captureDiagnosticContent: Bool?
    /// Backward-compatible capability selection. nil means recommended defaults.
    public var enabledCapabilities: Set<SetupCapability>?
    /// Beta 2 operating mode. nil decodes existing profiles as Cloud (Beta 1 behaviour).
    public var operatingMode: OperatingMode?
    /// Beta 2 local runtime models (Ollama tags). nil = auto-detect preferred models.
    public var localReasoningModel: String?
    public var localGroundingModel: String?
    /// Explicit compatibility fallback: route objectives to the Beta 1 objective engine. nil/false = Beta 2.
    public var useBeta1ObjectiveEngine: Bool?
    public init() {}

    public var selectedCapabilities: Set<SetupCapability> {
        let selected = enabledCapabilities ?? SetupCapability.recommended
        return conversationSkipped ? selected.subtracting([.conversation, .voice]) : selected.union([.conversation])
    }
}

public final class SetupStore: @unchecked Sendable {
    private let store: JSONStore<SetupState>
    private var value: SetupState
    private let l = NSLock()
    public init(paths: AppPaths) {
        store = JSONStore(url: paths.file("setup.json"))
        value = store.load(default: SetupState())
    }
    public var state: SetupState { l.lock(); defer { l.unlock() }; return value }
    public func update(_ f: (inout SetupState) -> Void) {
        l.lock(); f(&value); let v = value; l.unlock()
        try? store.save(v)
    }
    public func reopen() { update { $0.completed = false; $0.stage = .welcome } }
    /// Repair Setup: reopens at a later stage; every other preference is untouched.
    public func reopen(at stage: SetupStage) { update { $0.completed = false; $0.stage = stage } }
}

/// Persona/style text sent to the conversational engine. Language rule never
/// invents a language the user didn't choose.
public enum VoicePersona {
    public static func instruction(_ s: SetupState) -> String {
        let style: String = switch s.style {
        case .calm: "Speak calmly and unhurriedly."
        case .friendly: "Speak warmly and naturally, like a close friend."
        case .professional: "Speak clearly, concisely and professionally."
        }
        let lang: String = switch s.language {
        case .auto: "Reply in the language the user uses: English, Tamil, or Tanglish (Tamil words in Latin script)."
        case .english: "Reply in English unless the user explicitly asks otherwise."
        case .tamil: "Reply in Tamil."
        case .tanglish: "Reply in Tanglish: Tamil phrasing written and spoken casually, mixing English words."
        }
        let script = " Write Tamil only in Tamil script (or Latin letters for Tanglish); never mix in Devanagari, Telugu, Malayalam or other scripts. Keep app names, file and folder names and numbers exactly as the user said them."
        let user = s.userName.isEmpty ? "" : " The user's name is \(s.userName)."
        return "\(style) \(lang)\(script) Never answer in Hindi, Spanish, Korean or other languages unless the user clearly speaks them.\(user)"
    }
}

/// Gemini Live prebuilt voices (identifiers from Google's speech-generation
/// documentation). Google does not publish gender labels; the grouping is a
/// perceptual description to help choose, and every voice can be previewed.
public struct VoiceOption: Identifiable, Hashable, Sendable {
    public let id: String; public let character: String; public let feminine: Bool
}
public enum VoiceCatalog {
    public static let all: [VoiceOption] = [
        .init(id: "Puck", character: "Upbeat", feminine: false), .init(id: "Charon", character: "Informative", feminine: false),
        .init(id: "Fenrir", character: "Excitable", feminine: false), .init(id: "Orus", character: "Firm", feminine: false),
        .init(id: "Enceladus", character: "Breathy", feminine: false), .init(id: "Iapetus", character: "Clear", feminine: false),
        .init(id: "Umbriel", character: "Easy-going", feminine: false), .init(id: "Algieba", character: "Smooth", feminine: false),
        .init(id: "Algenib", character: "Gravelly", feminine: false), .init(id: "Rasalgethi", character: "Informative", feminine: false),
        .init(id: "Alnilam", character: "Firm", feminine: false), .init(id: "Schedar", character: "Even", feminine: false),
        .init(id: "Achird", character: "Friendly", feminine: false), .init(id: "Zubenelgenubi", character: "Casual", feminine: false),
        .init(id: "Sadachbia", character: "Lively", feminine: false), .init(id: "Sadaltager", character: "Knowledgeable", feminine: false),
        .init(id: "Zephyr", character: "Bright", feminine: true), .init(id: "Kore", character: "Firm", feminine: true),
        .init(id: "Leda", character: "Youthful", feminine: true), .init(id: "Aoede", character: "Breezy", feminine: true),
        .init(id: "Callirrhoe", character: "Easy-going", feminine: true), .init(id: "Autonoe", character: "Bright", feminine: true),
        .init(id: "Despina", character: "Smooth", feminine: true), .init(id: "Erinome", character: "Clear", feminine: true),
        .init(id: "Laomedeia", character: "Upbeat", feminine: true), .init(id: "Achernar", character: "Soft", feminine: true),
        .init(id: "Gacrux", character: "Mature", feminine: true), .init(id: "Pulcherrima", character: "Forward", feminine: true),
        .init(id: "Vindemiatrix", character: "Gentle", feminine: true), .init(id: "Sulafat", character: "Warm", feminine: true),
    ]
    public static func isValid(_ id: String) -> Bool { all.contains { $0.id == id } }
}

/// Provider that refuses with a clear reason — used when nothing is configured.
/// Never silently substitutes another provider.
public struct UnconfiguredProvider: ReasoningProvider {
    public let name = "None"
    public var modelIdentifier: String { "unconfigured" }
    public let reason: String
    public init(reason: String) { self.reason = reason }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        throw ProviderError.missingKey(reason)
    }
}

/// Explicit fallback: tries `primary`; uses `secondary` only for non-billing,
/// transient failures, and only when the user enabled it.
public struct FallbackProvider: ReasoningProvider {
    public let primary: ReasoningProvider, secondary: ReasoningProvider
    public var name: String { primary.name }
    public var modelIdentifier: String { primary.modelIdentifier }
    public init(primary: ReasoningProvider, secondary: ReasoningProvider) { self.primary = primary; self.secondary = secondary }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        do { return try await primary.complete(system: system, user: user, effort: effort) }
        catch ProviderError.budgetExceeded { throw ProviderError.budgetExceeded }
        catch { return try await secondary.complete(system: system, user: user, effort: effort) }
    }
}

public enum ReasoningFactory {
    public static func make(_ c: ReasoningChoice, secrets: SecretStore, cliAllowed: Bool) -> ReasoningProvider {
        switch c.method {
        case .api:
            guard let k = secrets.get(c.keyAccount), !k.isEmpty else { return UnconfiguredProvider(reason: c.label) }
            return c.vendor == .openai ? OpenAIProvider(secrets: secrets) : AnthropicProvider(secrets: secrets)
        case .cli:
            guard cliAllowed else { return UnconfiguredProvider(reason: "\(c.label) (not available in this edition)") }
            return CLIReasoningProvider(tool: c.vendor == .openai ? .codex : .claude)
        }
    }

    /// The configured reasoning engine. Unconfigured → refuses clearly.
    public static func make(_ s: SetupState, secrets: SecretStore, cliAllowed: Bool) -> ReasoningProvider {
        guard let p = s.primary else { return UnconfiguredProvider(reason: "reasoning engine") }
        let primary = make(p, secrets: secrets, cliAllowed: cliAllowed)
        if s.allowFallback, let sc = s.secondary, sc != p {
            let second = make(sc, secrets: secrets, cliAllowed: cliAllowed)
            if !(second is UnconfiguredProvider) { return FallbackProvider(primary: primary, secondary: second) }
        }
        return primary
    }
}

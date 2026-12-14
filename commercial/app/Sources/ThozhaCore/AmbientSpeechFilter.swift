import Foundation

/// AEC and Gemini's own speech detector remain the primary detectors. This
/// filter attenuates steady low-level noise; it never discards quiet speech.
public struct AmbientSpeechFilter: Sendable {
    public private(set) var floor: Float = 0.001
    public private(set) var threshold: Float = 0.002
    private var quiet: [Float] = []
    private var elapsed = 0.0
    private var hangover = 0.0

    public init() {}

    public mutating func gain(rms: Float, seconds: Double, sensitivity: Double, playing: Bool) -> Float {
        guard rms.isFinite, rms >= 0, seconds.isFinite, seconds > 0 else { return 1 }
        // Do not learn from our own playback. The lower quantile limits the
        // influence of speech, and the upward cap avoids chasing a loud phrase.
        if !playing {
            quiet.append(rms)
            elapsed += seconds
            if elapsed >= 0.6 {
                quiet.sort()
                let estimate = max(0.00025, quiet[quiet.count / 5])
                floor = estimate < floor ? 0.55 * floor + 0.45 * estimate : min(floor * 1.25, estimate, 0.012)
                quiet.removeAll(keepingCapacity: true)
                elapsed = 0
            }
        }
        threshold = max(0.0008, floor * Float(2.8 - 1.6 * min(1, max(0, sensitivity))))
        if rms >= threshold { hangover = 0.22; return 1 }
        if hangover > 0 { hangover -= seconds; return 1 }
        let ratio = min(1, rms / threshold)
        // Stronger attenuation during playback or steady low-level ambient chatter so
        // media audio and distant background conversations do not falsely trigger VAD.
        let baseGain: Float = playing ? 0.12 : 0.22
        return baseGain + (1 - baseGain) * ratio
    }
}

/// Lightweight addressed-speech & listening-mode gate. Keeps continuous listening
/// responsive while filtering out unaddressed background conversations in wake-word
/// mode and honoring immediate stay-quiet / stop-listening commands.
public struct AddressedSpeechGate: Sendable {
    public private(set) var attentionUntil: Date?
    public var attentionWindowSeconds: TimeInterval = 20

    public init(attentionWindowSeconds: TimeInterval = 20) {
        self.attentionWindowSeconds = attentionWindowSeconds
    }

    public mutating func openAttentionWindow(now: Date = Date()) {
        attentionUntil = now.addingTimeInterval(attentionWindowSeconds)
    }

    public mutating func closeAttentionWindow() {
        attentionUntil = nil
    }

    public static func containsWakeWord(_ text: String, assistantName: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let name = assistantName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = name.isEmpty ? "thozha" : name.lowercased()
        let lower = trimmed.lowercased()
        if lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: target) + #"\b"#, options: .regularExpression) != nil {
            return true
        }
        // Fuzzy match the opening 1-3 words against the assistant name for ASR variations (e.g. "Thoza", "Tosa").
        let words = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        for w in words.prefix(3) where w.count >= 3 {
            if EntityResolver.similarity(w, target) >= 0.78 { return true }
        }
        return false
    }

    public static func isStayQuietCommand(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.count <= 80 else { return false }
        let patterns = [
            #"^(?:hey\s+)?[a-z]+\s+(?:stay\s+quiet|be\s+quiet|stop\s+listening|mute(?:\s+yourself)?|go\s+quiet|shut\s+up|pause\s+listening)\.?$"#,
            #"^(?:please\s+)?(?:stay\s+quiet|be\s+quiet|stop\s+listening|mute\s+yourself|mute\s+mic|pause\s+listening|don'?t\s+listen)\.?$"#,
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }

    public mutating func shouldAcceptTurn(transcript: String, mode: ListeningMode, assistantName: String, now: Date = Date()) -> Bool {
        let woke = Self.containsWakeWord(transcript, assistantName: assistantName)
        if woke {
            openAttentionWindow(now: now)
            return true
        }
        switch mode {
        case .continuous, .pushToTalk:
            return true
        case .wakeWord:
            if let until = attentionUntil, now <= until {
                return true
            }
            return false
        }
    }

    /// Tool execution is stricter than conversational follow-up: in wake-word
    /// mode each tool-producing utterance must contain the wake word itself.
    /// A prior attention window may permit ordinary conversation, but it cannot
    /// authorize a later ambient utterance to trigger computer or data access.
    public mutating func shouldAuthorizeToolCall(name: String, transcript: String, mode: ListeningMode,
                                                 assistantName: String, pushToTalkActive: Bool,
                                                 now: Date = Date()) -> Bool {
        if name == "pause_listening" { return true }
        if mode == .pushToTalk && !pushToTalkActive { return false }
        if mode == .wakeWord {
            guard Self.containsWakeWord(transcript, assistantName: assistantName) else { return false }
            openAttentionWindow(now: now)
        }
        return true
    }
}

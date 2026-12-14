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
        if target == "thozha", lower.contains("தோழா") { return true }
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

    public static func isStayQuietCommand(_ text: String, assistantName: String = "Thozha") -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !lower.isEmpty, lower.count <= 100 else { return false }
        let phrases: Set<String> = [
            "stay quiet", "be quiet", "stop listening", "mute", "mute yourself", "mute mic",
            "go quiet", "pause listening", "don't listen", "dont listen", "shut up",
            "niruthu", "summa iru", "pesatha", "pesadhe", "kekadha", "kekaadhe",
            "நிறுத்து", "அமைதியா இரு", "அமைதியாக இரு", "கேட்காதே", "பேசாதே"
        ]
        func isPhrase(_ value: String) -> Bool {
            phrases.contains(value) || value.hasPrefix("please ") && phrases.contains(String(value.dropFirst(7)))
        }
        if isPhrase(lower) { return true }
        let words = lower.split(separator: " ")
        guard words.count >= 2 else { return false }
        for count in 1...min(3, words.count - 1) {
            let addressee = words.prefix(count).joined(separator: " ")
            let command = words.dropFirst(count).joined(separator: " ")
            if containsWakeWord(addressee, assistantName: assistantName), isPhrase(command) { return true }
        }
        return false
    }

    public func shouldPauseListening(transcript: String, mode: ListeningMode, assistantName: String,
                                     pushToTalkActive: Bool, pushToTalkTurnAuthorized: Bool = false,
                                     now: Date = Date()) -> Bool {
        guard Self.isStayQuietCommand(transcript, assistantName: assistantName) else { return false }
        switch mode {
        case .continuous: return true
        case .wakeWord: return Self.containsWakeWord(transcript, assistantName: assistantName)
        case .pushToTalk: return pushToTalkActive || pushToTalkTurnAuthorized
        }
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
                                                 pushToTalkTurnAuthorized: Bool = false,
                                                 now: Date = Date()) -> Bool {
        if name == "pause_listening" {
            return shouldPauseListening(transcript: transcript, mode: mode, assistantName: assistantName,
                                        pushToTalkActive: pushToTalkActive,
                                        pushToTalkTurnAuthorized: pushToTalkTurnAuthorized, now: now)
        }
        if mode == .pushToTalk && !pushToTalkActive && !pushToTalkTurnAuthorized { return false }
        if mode == .wakeWord {
            guard Self.containsWakeWord(transcript, assistantName: assistantName) else { return false }
            openAttentionWindow(now: now)
        }
        return true
    }
}

/// Captures authorization at utterance start so PTT authorization survives key-up
/// until the corresponding Live turn completes. The short TTL fails closed if a
/// provider loses the turn-completion event.
public struct VoiceTurnAuthorization: Sendable {
    public private(set) var transcript = ""
    private var pushToTalkDeadline: Date?

    public init() {}

    public mutating func beginPushToTalk(now: Date = Date()) {
        transcript = ""
        pushToTalkDeadline = now.addingTimeInterval(90)
    }

    public mutating func appendTranscript(_ text: String) {
        guard !text.isEmpty, transcript.utf8.count < 4096 else { return }
        transcript += String(text.prefix(4096 - transcript.count))
    }

    public func pushToTalkAuthorized(now: Date = Date()) -> Bool {
        guard let pushToTalkDeadline else { return false }
        return now <= pushToTalkDeadline
    }

    public mutating func interrupt(keepPushToTalk: Bool, now: Date = Date()) {
        transcript = ""
        if keepPushToTalk { pushToTalkDeadline = now.addingTimeInterval(90) }
        else { pushToTalkDeadline = nil }
    }

    public mutating func finish() {
        transcript = ""
        pushToTalkDeadline = nil
    }
}

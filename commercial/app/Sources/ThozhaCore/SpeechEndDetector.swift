import Foundation

/// Local, energy-based end-of-speech detector used only for latency telemetry.
/// Gemini Live owns turn-taking; this never ends a turn or gates audio.
/// Speech must be sustained (rejects clicks) and is ended after `hangover`
/// seconds below the gate (Freefall measured 500 ms as the shortest safe value).
public struct SpeechEndDetector: Sendable {
    public var onset: Double = 0.15
    public var hangover: Double = 0.5
    public var gateMultiple: Float = 1.8
    public private(set) var inSpeech = false
    private var voiced = 0.0
    private var silent = 0.0

    public init() {}

    public enum Event: Equatable, Sendable { case none, speechStart, speechEnd }

    /// Feed one capture buffer. While the assistant is speaking, input is ignored so its
    /// own echo can't produce speech-end stamps.
    public mutating func feed(rms: Float, gate: Float, seconds: Double, assistantSpeaking: Bool) -> Event {
        guard rms.isFinite, seconds > 0, !assistantSpeaking else {
            if assistantSpeaking { voiced = 0; silent = 0; inSpeech = false }
            return .none
        }
        let loud = rms > max(gate, 0.0005) * gateMultiple
        if loud {
            silent = 0; voiced += seconds
            if !inSpeech, voiced >= onset { inSpeech = true; return .speechStart }
        } else {
            voiced = 0
            if inSpeech {
                silent += seconds
                if silent >= hangover { inSpeech = false; silent = 0; return .speechEnd }
            }
        }
        return .none
    }

    public mutating func reset() { inSpeech = false; voiced = 0; silent = 0 }
}

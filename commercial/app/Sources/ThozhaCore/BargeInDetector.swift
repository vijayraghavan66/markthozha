import Foundation

/// Local barge-in detection on the realtime capture path.
///
/// Gemini Live reports `interrupted` only after its own server-side VAD has heard enough
/// speech and the event has crossed the network (typically several hundred ms). While the
/// model is speaking, this detector watches the echo-cancelled microphone RMS and asks the
/// player to duck immediately once sustained user speech clearly exceeds both the learned
/// ambient gate and the residual echo of our own playback. It never ends the turn by itself:
/// the server remains the authority, and if it does not confirm within `confirmWindow` the
/// detector reports `.restore` so the reply resumes at full volume (no lost speech).
public struct BargeInDetector: Sendable {
    public enum Decision: Equatable, Sendable { case none, duck, restore }

    /// Speech must persist this long before ducking (rejects clicks, coughs, keyboard).
    public var sustain: Double = 0.12
    /// How far above the ambient gate the mic must be.
    public var gateMultiple: Float = 2.2
    /// How far above the residual echo estimate (relative to playback RMS) the mic must be.
    public var echoMultiple: Float = 1.8
    /// If the server has not confirmed the interruption by then, restore playback.
    public var confirmWindow: Double = 1.2

    public private(set) var ducked = false
    private var above = 0.0
    private var sinceDuck = 0.0
    /// Learned ratio mic/playback while the model speaks and the user is silent (AEC residue).
    public private(set) var echoRatio: Float = 0.15

    public init() {}

    /// Feed one capture buffer. `playing` = model audio queued; `playRMS` = current playback RMS.
    public mutating func feed(micRMS: Float, playRMS: Float, gate: Float, seconds: Double, playing: Bool) -> Decision {
        guard micRMS.isFinite, playRMS.isFinite, seconds > 0 else { return .none }
        guard playing else {
            above = 0
            if ducked { ducked = false; sinceDuck = 0; return .restore }
            return .none
        }
        if ducked {
            sinceDuck += seconds
            if sinceDuck >= confirmWindow { ducked = false; sinceDuck = 0; above = 0; return .restore }
            return .none
        }
        let echoFloor = playRMS * echoRatio * echoMultiple
        let threshold = max(gate * gateMultiple, echoFloor, 0.004)
        if micRMS >= threshold {
            above += seconds
            if above >= sustain { ducked = true; sinceDuck = 0; above = 0; return .duck }
        } else {
            above = max(0, above - seconds)
            // Learn the echo residue only from clearly quiet frames while playback is audible.
            if playRMS > 0.01, micRMS < gate * gateMultiple {
                let r = min(1, micRMS / playRMS)
                echoRatio = 0.95 * echoRatio + 0.05 * max(0.02, r)
            }
        }
        return .none
    }

    /// The server confirmed (or the queue was flushed): reset for the next reply.
    public mutating func confirmed() { ducked = false; sinceDuck = 0; above = 0 }
}

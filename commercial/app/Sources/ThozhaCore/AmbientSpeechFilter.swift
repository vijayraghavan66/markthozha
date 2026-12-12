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
        return 0.35 + 0.65 * min(1, rms / threshold)
    }
}

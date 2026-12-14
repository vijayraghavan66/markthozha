import Foundation

/// Persisted controls for the optional Pointer overlay. The app UI and helper
/// process use the same keys so settings survive both view recreation and helper restart.
public struct PointerPreferences: Equatable, Sendable {
    public var size: Double
    public var glow: Double
    public var speed: Double
    public var trail: Bool
    public var panel: Bool
    /// Nil leaves the helper's system Reduce Motion preference in effect.
    public var reduceMotion: Bool?

    public init(defaults: UserDefaults = .standard) {
        size = Self.loadNumber("pointerSize", fallback: 1.0, in: 0.6...2.0, defaults: defaults)
        glow = Self.loadNumber("pointerGlow", fallback: 0.7, in: 0...1, defaults: defaults)
        speed = Self.loadNumber("pointerSpeed", fallback: 1.0, in: 0.3...3.0, defaults: defaults)
        trail = defaults.object(forKey: "pointerTrail") as? Bool ?? true
        panel = defaults.object(forKey: "pointerPanel") as? Bool ?? true
        reduceMotion = defaults.object(forKey: "pointerReduceMotion") as? Bool
    }

    public mutating func apply(_ values: [String: Any], defaults: UserDefaults = .standard) {
        if let value = values["size"] as? Double, value.isFinite {
            size = min(2.0, max(0.6, value)); defaults.set(size, forKey: "pointerSize")
        }
        if let value = values["glow"] as? Double, value.isFinite {
            glow = min(1.0, max(0, value)); defaults.set(glow, forKey: "pointerGlow")
        }
        if let value = values["speed"] as? Double, value.isFinite {
            speed = min(3.0, max(0.3, value)); defaults.set(speed, forKey: "pointerSpeed")
        }
        if let value = values["trail"] as? Bool { trail = value; defaults.set(value, forKey: "pointerTrail") }
        if let value = values["panel"] as? Bool { panel = value; defaults.set(value, forKey: "pointerPanel") }
        if let value = values["reduce_motion"] as? Bool { reduceMotion = value; defaults.set(value, forKey: "pointerReduceMotion") }
    }

    public var rendererPayload: [String: Any] {
        var payload: [String: Any] = ["size": size, "glow": glow, "speed": speed, "trail": trail, "panel": panel]
        if let reduceMotion { payload["reduce_motion"] = reduceMotion }
        return payload
    }

    private static func loadNumber(_ key: String, fallback: Double, in range: ClosedRange<Double>, defaults: UserDefaults) -> Double {
        guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

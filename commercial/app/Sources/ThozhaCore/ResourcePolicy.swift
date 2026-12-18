import Foundation

/// Background-resource policies (pure, tested) used by the app's timers and WebKit janitor.
public enum ResourcePolicy {
    public enum Pressure: Int, Sendable, Comparable {
        case normal = 0, warning = 1, critical = 2
        public static func < (a: Pressure, b: Pressure) -> Bool { a.rawValue < b.rawValue }
    }

    /// How long a hidden user tab may stay live before its WebKit process is suspended.
    /// Tightens under memory pressure, thermal pressure and Low Power Mode.
    public static func tabIdleThreshold(pressure: Pressure, thermal: ProcessInfo.ThermalState, lowPower: Bool) -> TimeInterval {
        switch pressure {
        case .critical: return 0
        case .warning: return 60
        case .normal: break
        }
        if thermal == .critical || thermal == .serious { return 120 }
        return lowPower ? 300 : 600
    }

    /// Audio meter cadence: full rate only while there is signal; a slow idle poll otherwise
    /// so silence costs ~3× fewer main-thread wakeups. Instantly returns to full rate on signal.
    public struct MeterCadence: Sendable, Equatable {
        public static let active: TimeInterval = 1.0 / 30
        public static let idle: TimeInterval = 1.0 / 10
        public private(set) var silentTicks = 0
        public private(set) var interval: TimeInterval = active
        /// Ticks of silence (at the active rate) before slowing down: ~0.5 s.
        public let settle: Int
        public init(settle: Int = 15) { self.settle = settle }
        /// Records one tick; returns true when the interval changed (caller reschedules its timer).
        public mutating func tick(mic: Float, play: Float, testing: Bool) -> Bool {
            let signal = testing || mic > 0.001 || play > 0.001
            silentTicks = signal ? 0 : silentTicks + 1
            let next = signal || silentTicks < settle ? Self.active : Self.idle
            defer { interval = next }
            return next != interval
        }
    }
}

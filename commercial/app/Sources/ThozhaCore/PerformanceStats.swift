import Foundation

/// Rolling latency samples (e.g. voice: end of user speech → first model audio).
/// Pure, bounded and measurement-only: it reports what was observed, nothing synthetic.
public struct LatencyStats: Sendable, Equatable {
    public private(set) var samples: [Int] = []
    public let capacity: Int
    public init(capacity: Int = 50) { self.capacity = max(1, capacity) }

    public mutating func record(_ ms: Int) {
        guard ms >= 0, ms < 120_000 else { return }   // discard clock glitches / abandoned turns
        samples.append(ms)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }
    public func percentile(_ p: Double) -> Int? {
        guard !samples.isEmpty else { return nil }
        let s = samples.sorted()
        let idx = min(s.count - 1, max(0, Int((Double(s.count - 1) * p).rounded())))
        return s[idx]
    }
    public var summary: String {
        guard let p50 = percentile(0.5), let p95 = percentile(0.95) else { return "no samples" }
        return "n=\(samples.count) p50=\(p50)ms p95=\(p95)ms"
    }
}

/// Frame-pacing summary for one sampling window of display-link intervals (seconds).
public struct FramePacingSummary: Sendable, Equatable {
    public let frames: Int
    public let refreshHz: Double
    public let p50ms: Double
    public let p99ms: Double
    /// Share of frames delivered within 1.5× the display's refresh budget.
    public let onTime: Double
    /// Frames that took more than twice the budget (visible hitches).
    public let hitches: Int

    public static func compute(intervals: [Double], budget: Double) -> FramePacingSummary? {
        guard intervals.count > 10, budget > 0 else { return nil }
        let s = intervals.sorted()
        let p50 = s[s.count / 2], p99 = s[min(s.count - 1, Int(Double(s.count) * 0.99))]
        let onTime = Double(s.filter { $0 <= budget * 1.5 }.count) / Double(s.count)
        return FramePacingSummary(frames: s.count, refreshHz: 1 / budget, p50ms: p50 * 1000, p99ms: p99 * 1000,
                                  onTime: onTime, hitches: s.filter { $0 > budget * 2 }.count)
    }
    public var line: String {
        String(format: "refresh=%.0fHz frames=%d p50=%.2fms p99=%.2fms on_time=%.1f%% hitches=%d",
               refreshHz, frames, p50ms, p99ms, onTime * 100, hitches)
    }
}

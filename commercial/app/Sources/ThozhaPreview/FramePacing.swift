import AppKit
import QuartzCore

/// Frame-pacing instrumentation. Off by default; enable with the environment variable THOZHA_FRAME_PACING=1.
/// Samples the display link of the window it is attached to and logs a summary every 5 seconds:
/// refresh rate, frames, p50/p99 frame interval and the share of frames within the refresh budget.
/// It only measures; it makes no claim about achieved FPS by itself.
@MainActor
final class FramePacingMonitor: NSObject {
    static let shared = FramePacingMonitor()
    static var enabled: Bool { ProcessInfo.processInfo.environment["THOZHA_FRAME_PACING"] == "1" }
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var windowStart: CFTimeInterval = 0
    private(set) var lastSummary = ""

    func attach(to view: NSView) {
        guard Self.enabled, link == nil else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }
    func detach() { link?.invalidate(); link = nil; last = 0; intervals.removeAll() }

    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        if last > 0 { intervals.append(now - last) }
        last = now
        if windowStart == 0 { windowStart = now }
        guard now - windowStart >= 5 else { return }
        report(budget: l.duration)
        intervals.removeAll(); windowStart = now
    }
    private func report(budget: CFTimeInterval) {
        guard intervals.count > 10 else { return }
        let s = intervals.sorted()
        let p50 = s[s.count / 2], p99 = s[min(s.count - 1, Int(Double(s.count) * 0.99))]
        let onTime = Double(s.filter { $0 <= budget * 1.5 }.count) / Double(s.count)
        lastSummary = String(format: "frames=%d budget=%.2fms p50=%.2fms p99=%.2fms on_time=%.1f%%",
                             s.count, budget * 1000, p50 * 1000, p99 * 1000, onTime * 100)
        NSLog("[ThozhaFramePacing] %@", lastSummary)
    }
}

/// Attach inside any SwiftUI hierarchy to sample the hosting window.
import SwiftUI
struct FramePacingProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { FramePacingMonitor.shared.attach(to: v) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

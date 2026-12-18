import AppKit
import QuartzCore
import SwiftUI
import ThozhaCore

/// Frame-pacing instrumentation. Off by default; enable with THOZHA_FRAME_PACING=1.
/// One display link per instrumented surface (main window, browser, island), each sampling the
/// display its window is on, so 60 Hz and 120 Hz (ProMotion) displays report their own budget.
/// It only measures; it makes no claim about achieved FPS by itself.
@MainActor
final class FramePacingMonitor: NSObject {
    static var enabled: Bool { ProcessInfo.processInfo.environment["THOZHA_FRAME_PACING"] == "1" }
    private static var monitors: [String: FramePacingMonitor] = [:]
    /// Latest summary per surface, shown in diagnostics.
    static var summaries: [String: String] = [:]

    static func monitor(for surface: String) -> FramePacingMonitor {
        if let m = monitors[surface] { return m }
        let m = FramePacingMonitor(surface: surface); monitors[surface] = m; return m
    }

    let surface: String
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var windowStart: CFTimeInterval = 0
    init(surface: String) { self.surface = surface }

    func attach(to view: NSView) {
        guard Self.enabled, link == nil else { return }
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        // Request the display's full rate; on ProMotion this allows up to 120 Hz.
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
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
        if let s = FramePacingSummary.compute(intervals: intervals, budget: l.duration) {
            Self.summaries[surface] = s.line
            NSLog("[ThozhaFramePacing] surface=%@ %@", surface, s.line)
        }
        intervals.removeAll(); windowStart = now
    }
}

/// Attach inside any SwiftUI hierarchy to sample the hosting window's display.
struct FramePacingProbe: NSViewRepresentable {
    var surface: String = "main"
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        let s = surface
        DispatchQueue.main.async { FramePacingMonitor.monitor(for: s).attach(to: v) }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
    static func dismantleNSView(_ v: NSView, coordinator: ()) {}
}

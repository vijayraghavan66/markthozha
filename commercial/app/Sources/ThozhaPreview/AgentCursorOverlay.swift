import AppKit
import QuartzCore
import ThozhaCore

/// Native, click-through overlay that draws the AI cursor(s) above the web views. Nothing is injected into pages and
/// the user's system cursor is never touched. Core Animation drives all motion on the GPU, so there is no timer or
/// display link: with no active agents nothing is scheduled at all.
final class AgentCursorOverlay: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    private static let palette: [NSColor] = [
        NSColor(calibratedRed: 0.40, green: 0.55, blue: 1.00, alpha: 1), NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.35, alpha: 1),
        NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.65, alpha: 1), NSColor(calibratedRed: 0.85, green: 0.45, blue: 0.95, alpha: 1),
        NSColor(calibratedRed: 0.95, green: 0.80, blue: 0.30, alpha: 1), NSColor(calibratedRed: 0.55, green: 0.85, blue: 0.95, alpha: 1)]

    private final class Entry { let root = CALayer(); let arrow = CAShapeLayer(); let box = CAShapeLayer(); var seq = 0; var tab = "" }
    private var entries: [String: Entry] = [:]
    private var idleWork: DispatchWorkItem?
    private var reduceMotion: Bool { AgentCursorModel.shared.reducedMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.masksToBounds = true }
    required init?(coder: NSCoder) { fatalError() }

    /// frames: tab id -> (web view frame in this view, page zoom)
    func refresh(frames: [String: (NSRect, Double)]) {
        let model = AgentCursorModel.shared
        let now = Date().timeIntervalSince1970
        var seen = Set<String>()
        for (tab, (frame, zoom)) in frames {
            for c in model.visible(tab: tab, now: now) {
                seen.insert(c.agent)
                let e = entries[c.agent] ?? make(c)
                e.tab = tab
                let p = AgentCursorModel.viewPoint(x: c.x, y: c.y, zoom: zoom, originX: frame.minX, originY: frame.minY)
                let clamped = CGPoint(x: min(max(p.0, frame.minX), frame.maxX), y: min(max(p.1, frame.minY), frame.maxY))
                CATransaction.begin()
                // Distance-scaled glide (0.12–0.30 s); a new target simply retargets from the current presentation position,
                // so overlapping actions stay interruptible. Execution never waits for it.
                let dist = e.root.opacity == 0 ? 0 : hypot(clamped.x - e.root.position.x, clamped.y - e.root.position.y)
                CATransaction.setAnimationDuration(reduceMotion ? 0 : min(0.30, 0.12 + Double(dist) / 4000))
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1))
                e.root.position = clamped; e.root.opacity = 1
                if c.rect.count == 4 {
                    let r = CGRect(x: frame.minX + c.rect[0] * zoom, y: frame.minY + c.rect[1] * zoom, width: c.rect[2] * zoom, height: c.rect[3] * zoom)
                        .intersection(frame)
                    e.box.path = r.isNull ? nil : CGPath(roundedRect: r.insetBy(dx: -2, dy: -2), cornerWidth: 5, cornerHeight: 5, transform: nil)
                    e.box.frame = bounds
                } else { e.box.path = nil }
                CATransaction.commit()
                if c.pulseSeq != e.seq { e.seq = c.pulseSeq; pulse(e, c) }
            }
        }
        for (agent, e) in entries where !seen.contains(agent) { e.root.removeFromSuperlayer(); e.box.removeFromSuperlayer(); entries[agent] = nil }
        scheduleIdleCheck(active: !seen.isEmpty)
    }

    private func make(_ c: AgentCursorModel.Cursor) -> Entry {
        let e = Entry(); let color = Self.palette[c.colorIndex % Self.palette.count]
        let path = CGMutablePath()
        path.move(to: .zero); path.addLine(to: CGPoint(x: 0, y: 17)); path.addLine(to: CGPoint(x: 4.5, y: 13)); path.addLine(to: CGPoint(x: 7.5, y: 19.5))
        path.addLine(to: CGPoint(x: 10, y: 18.3)); path.addLine(to: CGPoint(x: 7, y: 12)); path.addLine(to: CGPoint(x: 12.5, y: 12)); path.closeSubpath()
        e.arrow.path = path; e.arrow.fillColor = color.cgColor; e.arrow.strokeColor = NSColor.white.withAlphaComponent(0.95).cgColor; e.arrow.lineWidth = 1.2
        e.arrow.shadowColor = NSColor.black.cgColor; e.arrow.shadowOpacity = 0.28; e.arrow.shadowRadius = 2.5; e.arrow.shadowOffset = CGSize(width: 0, height: 1)
        e.root.addSublayer(e.arrow); e.root.opacity = 0
        e.box.fillColor = color.withAlphaComponent(0.08).cgColor; e.box.strokeColor = color.withAlphaComponent(0.85).cgColor; e.box.lineWidth = 1.5
        layer?.addSublayer(e.box); layer?.addSublayer(e.root)
        entries[c.agent] = e
        return e
    }

    /// Plays only because the execution layer reported that the action really ran.
    private func pulse(_ e: Entry, _ c: AgentCursorModel.Cursor) {
        if reduceMotion { return }
        let color = Self.palette[c.colorIndex % Self.palette.count]
        let ring = CAShapeLayer(); ring.path = CGPath(ellipseIn: CGRect(x: -9, y: -9, width: 18, height: 18), transform: nil)
        ring.fillColor = nil; ring.strokeColor = color.cgColor; ring.lineWidth = 1.6; ring.opacity = 0
        e.root.addSublayer(ring)
        let times: Int = c.pulse == .doubleClick ? 2 : 1
        let grow = CABasicAnimation(keyPath: "transform.scale"); grow.fromValue = 0.4; grow.toValue = c.pulse == .scroll || c.pulse == .drag ? 2.4 : 1.8
        let fade = CABasicAnimation(keyPath: "opacity"); fade.fromValue = c.pulse == .hover ? 0.35 : 0.9; fade.toValue = 0
        let g = CAAnimationGroup(); g.animations = [grow, fade]; g.duration = c.pulse == .type ? 0.5 : 0.35; g.repeatCount = Float(times)
        g.isRemovedOnCompletion = true
        CATransaction.begin(); CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(g, forKey: "p"); CATransaction.commit()
        if c.pulse == .click || c.pulse == .doubleClick || c.pulse == .rightClick {
            let sq = CAKeyframeAnimation(keyPath: "transform.scale"); sq.values = [1, 0.82, 1]; sq.duration = 0.18
            e.arrow.add(sq, forKey: "squish")
        }
    }

    private func scheduleIdleCheck(active: Bool) {
        idleWork?.cancel(); idleWork = nil
        guard active else { return }
        let w = DispatchWorkItem { [weak self] in self?.needsRefresh?() }
        idleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + AgentCursorModel.idleHide + 0.1, execute: w)
    }
    /// Set by the host so the overlay can re-evaluate (and fade out idle cursors) without polling.
    var needsRefresh: (() -> Void)?
}

// Thozha Pointer — native macOS overlay (commercial-edition candidate).
//
// Copyright (c) 2026 Vijay Raghavan P. All rights reserved.
// Provenance: written from the functional specification in
// commercial/docs/POINTER-SPEC.md. It contains no code from Mark LVIII,
// PyQt6/Qt or the personal edition's gui/ghost_cursor.py; it links only
// Apple system frameworks (AppKit, QuartzCore, Foundation).
//
// Control protocol: newline-delimited JSON on stdin, events on stdout.
// Coordinates are global top-left points (the space used by Accessibility
// and Quartz), so a controller can pass AXFrame values unchanged.
//
//   {"cmd":"move","x":400,"y":300,"mode":"guide|execute"}
//   {"cmd":"highlight","x":..,"y":..,"w":..,"h":..,"radius":8}
//   {"cmd":"guide","title":"Step 2 of 3","text":"Click Save","kind":"show|guide|explain|do"}
//   {"cmd":"click"}          // ripple at the current hotspot (visual only)
//   {"cmd":"clear"}          // remove highlight + panel
//   {"cmd":"config", "size":1.0,"glow":0.7,"trail":true,"speed":1.0,"panel":true,"reduce_motion":false}
//   {"cmd":"hide"} / {"cmd":"quit"}
//
// Events: {"event":"ready"}, {"event":"arrived","x":..,"y":..},
//         {"event":"stats","frames":..,"p50_ms":..,"p99_ms":..,"hz":..}
//
// The overlay never accepts mouse events, never takes focus and never
// performs input itself: it is a renderer. Real actions stay in the
// controller, which owns authorization and verification.

import AppKit
import QuartzCore

// MARK: - Model

struct PointerConfig {
    var size: CGFloat = 1.0
    var glow: CGFloat = 0.7
    var trail = true
    var speed: CGFloat = 1.0
    var panel = true
    var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
}

struct Ripple { var center: CGPoint; var start: CFTimeInterval }
struct TrailPoint { var p: CGPoint; var t: CFTimeInterval }

final class PointerState {
    var config = PointerConfig()
    var visible = false
    var pos = CGPoint(x: -100, y: -100)       // global top-left points
    var vel = CGVector.zero
    var target = CGPoint(x: -100, y: -100)
    var execute = false
    var arrivedReported = true
    var highlight: CGRect?
    var highlightRadius: CGFloat = 8
    var highlightBorn: CFTimeInterval = 0
    var guideTitle = ""
    var guideText = ""
    var guideKind = "guide"
    var ripples: [Ripple] = []
    var trail: [TrailPoint] = []
    var lastTick: CFTimeInterval = 0
    var frameIntervals: [Double] = []

    /// Semi-implicit Euler on a critically damped spring. Interruptible:
    /// changing `target` mid-flight keeps the current velocity.
    func step(_ dt: CGFloat, now: CFTimeInterval) -> Bool {
        let stiffness: CGFloat = (execute ? 900 : 260) * config.speed * config.speed
        let damping = 2 * sqrt(stiffness)
        let dx = target.x - pos.x, dy = target.y - pos.y
        if config.reduceMotion {
            pos = target; vel = .zero
        } else {
            vel.dx += (stiffness * dx - damping * vel.dx) * dt
            vel.dy += (stiffness * dy - damping * vel.dy) * dt
            pos.x += vel.dx * dt; pos.y += vel.dy * dt
        }
        if config.trail && !config.reduceMotion && hypot(vel.dx, vel.dy) > 40 {
            trail.append(TrailPoint(p: pos, t: now))
        }
        trail.removeAll { now - $0.t > 0.16 }
        ripples.removeAll { now - $0.start > 0.42 }
        let settled = hypot(dx, dy) < 0.5 && hypot(vel.dx, vel.dy) < 5
        if settled { pos = target; vel = .zero }
        return settled
    }
}

// MARK: - Geometry

enum Geo {
    /// Height of the primary display: the pivot between AX top-left and
    /// Cocoa bottom-left global coordinates on every attached screen.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
    static func toCocoa(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight - p.y) }
    static func toCocoa(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Pick the side of `target` with the most free space on its screen and
    /// place a `size` panel there so it never covers the control.
    static func panelFrame(size: CGSize, avoiding target: CGRect, anchor: CGPoint) -> CGRect {
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main!
        let vis = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let gap: CGFloat = 18
        let candidates: [(CGRect, CGFloat)] = [
            (CGRect(x: target.midX - size.width / 2, y: target.minY - gap - size.height, width: size.width, height: size.height), target.minY - vis.minY),
            (CGRect(x: target.midX - size.width / 2, y: target.maxY + gap, width: size.width, height: size.height), vis.maxY - target.maxY),
            (CGRect(x: target.maxX + gap, y: target.midY - size.height / 2, width: size.width, height: size.height), vis.maxX - target.maxX),
            (CGRect(x: target.minX - gap - size.width, y: target.midY - size.height / 2, width: size.width, height: size.height), target.minX - vis.minX),
        ]
        for (rect, _) in candidates.sorted(by: { $0.1 > $1.1 }) {
            var r = rect
            r.origin.x = min(max(r.minX, vis.minX), vis.maxX - r.width)
            r.origin.y = min(max(r.minY, vis.minY), vis.maxY - r.height)
            if !r.intersects(target.insetBy(dx: -6, dy: -6)) { return r }
        }
        return CGRect(origin: CGPoint(x: vis.minX, y: vis.minY), size: size)
    }
}

// MARK: - Rendering

final class OverlayView: NSView {
    let state: PointerState
    init(state: PointerState, frame: CGRect) { self.state = state; super.init(frame: frame) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { false }

    /// Convert a global Cocoa point into this view's coordinates.
    private func local(_ p: CGPoint) -> CGPoint {
        guard let w = window else { return p }
        return CGPoint(x: p.x - w.frame.minX, y: p.y - w.frame.minY)
    }
    private func local(_ r: CGRect) -> CGRect {
        CGRect(origin: local(r.origin), size: r.size)
    }

    static let pearl = NSColor(calibratedRed: 0.97, green: 0.96, blue: 0.99, alpha: 1)
    static let pearlShade = NSColor(calibratedRed: 0.80, green: 0.80, blue: 0.88, alpha: 1)
    static let ink = NSColor(calibratedWhite: 0.05, alpha: 1)

    override func draw(_ dirty: NSRect) {
        guard state.visible, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let now = CACurrentMediaTime()
        if let h = state.highlight { drawHalo(ctx, Geo.toCocoa(h), now: now) }
        drawTrail(ctx, now: now)
        for r in state.ripples { drawRipple(ctx, r, now: now) }
        drawCursor(ctx, at: local(Geo.toCocoa(state.pos)))
        if state.config.panel, !state.guideText.isEmpty { drawPanel(ctx) }
    }

    /// Two-tone rounded halo: a dark outer hairline and a pearl inner line
    /// stay legible on light and dark apps without sampling the screen
    /// (no Screen Recording permission needed). Execution uses a tighter,
    /// brighter halo than guidance so the two are distinguishable.
    private func drawHalo(_ ctx: CGContext, _ global: CGRect, now: CFTimeInterval) {
        let age = CGFloat(min(1, (now - state.highlightBorn) / 0.22))
        let ease = state.config.reduceMotion ? 1 : 1 - pow(1 - age, 3)
        let pad: CGFloat = (state.execute ? 3 : 6) + (1 - ease) * 10
        let rect = local(global).insetBy(dx: -pad, dy: -pad)
        let radius = state.highlightRadius + pad
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.setAlpha(ease)
        ctx.setShadow(offset: .zero, blur: 14 * state.config.glow,
                      color: OverlayView.pearl.withAlphaComponent(0.55 * state.config.glow).cgColor)
        ctx.addPath(path); ctx.setStrokeColor(OverlayView.ink.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(3.5); ctx.strokePath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path); ctx.setStrokeColor(OverlayView.pearl.withAlphaComponent(state.execute ? 1 : 0.85).cgColor)
        ctx.setLineWidth(state.execute ? 2 : 1.5); ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawTrail(_ ctx: CGContext, now: CFTimeInterval) {
        let pts = state.trail
        guard pts.count > 1 else { return }
        ctx.saveGState(); ctx.setLineCap(.round)
        for i in 1..<pts.count {
            let life = CGFloat(1 - (now - pts[i].t) / 0.16)
            guard life > 0 else { continue }
            ctx.setStrokeColor(OverlayView.pearl.withAlphaComponent(0.35 * life * state.config.glow).cgColor)
            ctx.setLineWidth(4 * life * state.config.size)
            ctx.move(to: local(Geo.toCocoa(pts[i - 1].p)))
            ctx.addLine(to: local(Geo.toCocoa(pts[i].p)))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawRipple(_ ctx: CGContext, _ r: Ripple, now: CFTimeInterval) {
        let t = CGFloat((now - r.start) / 0.42)
        let ease = 1 - pow(1 - t, 3)
        let radius = 4 + 18 * ease * state.config.size
        let c = local(Geo.toCocoa(r.center))
        ctx.saveGState()
        ctx.setStrokeColor(OverlayView.pearl.withAlphaComponent(0.8 * (1 - t)).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        ctx.restoreGState()
    }

    /// Original Thozha mark: a slim, slightly swept dart with a concave
    /// tail. The hotspot is the exact tip at `tip`.
    private func drawCursor(_ ctx: CGContext, at tip: CGPoint) {
        let s = 1.0 * state.config.size
        let path = CGMutablePath()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 5.2 * s, y: -17.5 * s))
        path.addQuadCurve(to: CGPoint(x: 13.5 * s, y: -12.8 * s), control: CGPoint(x: 7.4 * s, y: -12.2 * s))
        path.closeSubpath()
        var t = CGAffineTransform(translationX: tip.x, y: tip.y)
        let shape = path.copy(using: &t)!
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 10 * state.config.glow + 2,
                      color: OverlayView.pearl.withAlphaComponent(0.45 * state.config.glow + 0.1).cgColor)
        ctx.addPath(shape); ctx.setFillColor(OverlayView.pearl.cgColor); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        // Pearl sheen: clip and lay a soft diagonal gradient.
        ctx.addPath(shape); ctx.clip()
        let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [OverlayView.pearl.cgColor, OverlayView.pearlShade.cgColor] as CFArray,
                              locations: [0.2, 1])!
        ctx.drawLinearGradient(grad, start: tip, end: CGPoint(x: tip.x + 12 * s, y: tip.y - 16 * s), options: [])
        ctx.resetClip()
        ctx.addPath(shape); ctx.setStrokeColor(OverlayView.ink.withAlphaComponent(0.6).cgColor)
        ctx.setLineWidth(0.8); ctx.setLineJoin(.round); ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawPanel(_ ctx: CGContext) {
        let titleAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: OverlayView.pearl.withAlphaComponent(0.55)]
        let textAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: OverlayView.pearl]
        let kindLabel = ["show": "SHOW ME", "guide": "YOUR TURN", "explain": "EXPLAIN", "do": "DOING IT"][state.guideKind] ?? ""
        let title = NSAttributedString(string: [kindLabel, state.guideTitle].filter { !$0.isEmpty }.joined(separator: "  ·  "), attributes: titleAttr)
        let body = NSAttributedString(string: state.guideText, attributes: textAttr)
        let maxW: CGFloat = 300
        let bodyRect = body.boundingRect(with: CGSize(width: maxW, height: 200), options: [.usesLineFragmentOrigin])
        let size = CGSize(width: max(min(maxW, bodyRect.width), title.size().width) + 28,
                          height: bodyRect.height + title.size().height + 26)
        let anchorG = Geo.toCocoa(state.target)
        let avoid = state.highlight.map { Geo.toCocoa($0) } ?? CGRect(x: anchorG.x - 4, y: anchorG.y - 22, width: 22, height: 26)
        let frame = local(Geo.panelFrame(size: size, avoiding: avoid, anchor: anchorG))
        let path = CGPath(roundedRect: frame, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 18, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.addPath(path); ctx.setFillColor(NSColor(calibratedWhite: 0.02, alpha: 0.94).cgColor); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path); ctx.setStrokeColor(OverlayView.pearl.withAlphaComponent(0.14).cgColor)
        ctx.setLineWidth(1); ctx.strokePath()
        ctx.restoreGState()
        title.draw(at: CGPoint(x: frame.minX + 14, y: frame.maxY - 12 - title.size().height))
        body.draw(with: CGRect(x: frame.minX + 14, y: frame.minY + 12, width: maxW, height: bodyRect.height),
                  options: [.usesLineFragmentOrigin])
    }
}

// MARK: - Windows and display-synchronised loop

final class Overlay: NSObject {
    let state = PointerState()
    var windows: [NSWindow] = []
    var links: [CADisplayLink] = []
    var idleFrames = 0

    func rebuildWindows() {
        windows.forEach { $0.orderOut(nil) }; links.forEach { $0.invalidate() }
        windows = []; links = []
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false
            w.ignoresMouseEvents = true                // never intercepts user input
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.sharingType = .readOnly
            w.setFrame(screen.frame, display: false)
            w.contentView = OverlayView(state: state, frame: CGRect(origin: .zero, size: screen.frame.size))
            w.orderFrontRegardless()
            windows.append(w)
            // One display link per screen ticks at that screen's refresh rate.
            let link = w.contentView!.displayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            links.append(link)
        }
    }

    @objc func tick(_ link: CADisplayLink) {
        // Drive physics from the first link only; others just redraw.
        guard link === links.first else { return }
        let now = link.timestamp
        if state.lastTick > 0 { state.frameIntervals.append((now - state.lastTick) * 1000) }
        let dt = CGFloat(min(1.0 / 30, max(1.0 / 240, now - state.lastTick)))
        state.lastTick = now
        let settled = state.step(dt, now: CACurrentMediaTime())
        if settled && !state.arrivedReported {
            state.arrivedReported = true
            emit(["event": "arrived", "x": state.pos.x, "y": state.pos.y])
        }
        let animating = !settled || !state.ripples.isEmpty || !state.trail.isEmpty
            || (state.highlight != nil && CACurrentMediaTime() - state.highlightBorn < 0.3)
        idleFrames = animating ? 0 : idleFrames + 1
        if idleFrames < 3 { windows.forEach { $0.contentView?.needsDisplay = true } }
        // Pause the links entirely when nothing moves: zero idle CPU.
        if idleFrames > 30 { links.forEach { $0.isPaused = true } }
    }

    func wake() { idleFrames = 0; links.forEach { $0.isPaused = false } }

    func handle(_ msg: [String: Any]) {
        let num = { (k: String) -> CGFloat? in (msg[k] as? NSNumber).map { CGFloat(truncating: $0) } }
        switch msg["cmd"] as? String {
        case "move":
            guard let x = num("x"), let y = num("y") else { return }
            state.execute = (msg["mode"] as? String) == "execute"
            if !state.visible { state.pos = CGPoint(x: x - 60, y: y + 40); state.visible = true }
            state.target = CGPoint(x: x, y: y); state.arrivedReported = false
        case "highlight":
            guard let x = num("x"), let y = num("y"), let w = num("w"), let h = num("h") else { return }
            state.highlight = CGRect(x: x, y: y, width: w, height: h)
            state.highlightRadius = num("radius") ?? 8
            state.highlightBorn = CACurrentMediaTime()
        case "guide":
            state.guideTitle = msg["title"] as? String ?? ""
            state.guideText = msg["text"] as? String ?? ""
            state.guideKind = msg["kind"] as? String ?? "guide"
        case "click":
            guard state.visible else { return }
            // A visual click belongs to the control, not the cursor's in-flight position.
            let point: CGPoint
            if let x = num("x"), let y = num("y"), x.isFinite, y.isFinite { point = CGPoint(x: x, y: y) }
            else { point = state.target }
            state.ripples.append(Ripple(center: point, start: CACurrentMediaTime()))
        case "clear":
            state.highlight = nil; state.guideText = ""; state.guideTitle = ""
        case "hide":
            state.visible = false; state.highlight = nil; state.guideText = ""; state.trail = []
            windows.forEach { $0.contentView?.needsDisplay = true }
        case "config":
            if let v = num("size") { state.config.size = min(2, max(0.6, v)) }
            if let v = num("glow") { state.config.glow = min(1, max(0, v)) }
            if let v = num("speed") { state.config.speed = min(3, max(0.3, v)) }
            if let v = msg["trail"] as? Bool { state.config.trail = v }
            if let v = msg["panel"] as? Bool { state.config.panel = v }
            if let v = msg["reduce_motion"] as? Bool { state.config.reduceMotion = v }
        case "stats":
            emitStats()
        case "quit":
            emitStats(); NSApp.terminate(nil)
        default: break
        }
        wake()
    }

    func emitStats() {
        let f = state.frameIntervals.sorted()
        guard !f.isEmpty else { emit(["event": "stats", "frames": 0]); return }
        let p = { (q: Double) in f[min(f.count - 1, Int(Double(f.count) * q))] }
        let hz = NSScreen.screens.first?.maximumFramesPerSecond ?? 0
        emit(["event": "stats", "frames": f.count, "p50_ms": p(0.5), "p99_ms": p(0.99), "hz": hz])
    }
}

func emit(_ obj: [String: Any]) {
    if let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) {
        print(s); fflush(stdout)
    }
}

// MARK: - Entry

let app = NSApplication.shared
app.setActivationPolicy(.accessory)          // no Dock icon, never steals focus
let overlay = Overlay()
overlay.rebuildWindows()
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                       object: nil, queue: .main) { _ in overlay.rebuildWindows() }

Thread.detachNewThread {
    while let line = readLine() {
        guard let data = line.data(using: .utf8),
              let msg = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
        DispatchQueue.main.async { overlay.handle(msg) }
    }
    DispatchQueue.main.async { overlay.emitStats(); NSApp.terminate(nil) }   // controller closed stdin
}
emit(["event": "ready", "screens": NSScreen.screens.count])
app.run()

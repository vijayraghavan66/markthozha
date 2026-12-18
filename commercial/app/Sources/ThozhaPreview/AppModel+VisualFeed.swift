import Foundation
import AppKit
import WebKit
import ThozhaCore

/// Adaptive, change-gated visual awareness for Gemini Live: a low-resolution JPEG of the *active
/// integrated-browser tab only* (never the desktop), at most ~1/s and under a per-minute budget,
/// sent only while a voice session is open. Private, unauthorized and sensitive tabs are never sent;
/// if sensitive inputs are present and cannot be masked, the frame is suppressed.
extension AppModel {
    static let visualMaskJS = """
    (()=>{const sel='input[type=password],input[autocomplete*=cc-],input[autocomplete*=password],input[name*=card i],input[name*=cvv i],input[autocomplete=one-time-code]';
    const els=[...document.querySelectorAll(sel)].filter(e=>{const r=e.getBoundingClientRect();return r.width>0&&r.height>0&&r.bottom>0&&r.top<innerHeight});
    const s=devicePixelRatio||1;return els.map(e=>{const r=e.getBoundingClientRect();return [r.left,r.top,r.width,r.height]})})()
    """

    func startVisualFeed() {
        visualFeedTask?.cancel()
        visualFeedTask = Task { @MainActor [weak self] in
            var gate = FrameGate()
            var budget = VisualFrameBudget(minIntervalNanos: 1_000_000_000, maxFramesPerMinute: 20)
            var lastTab: UUID?
            while !Task.isCancelled {
                // Adaptive cadence: faster while the user is speaking or a tool is running, slow when idle.
                let busy = self?.liveInteractionActive ?? false
                try? await Task.sleep(for: .milliseconds(busy ? 700 : 2_000))
                guard let self, self.visualAwarenessEnabled, let live = self.live, live.isOpen else { continue }
                guard let t = BrowserStore.shared.current, !t.isPrivate, !t.suspended, BrowserStore.shared.aiAllowed(t),
                      let u = t.url, ["http", "https"].contains(u.scheme ?? ""),
                      !BrowserPrivacyPolicy.isSensitive(url: u.absoluteString, title: t.title) else { continue }
                if lastTab != t.id { gate.reset(); lastTab = t.id }
                guard let frame = await Self.captureMasked(t.webView) else { continue }
                let changed = frame.grid.withUnsafeBytes { _ in true } && gate.feed(frame.grid, width: frame.w, height: frame.h) != nil
                guard budget.admit(changed: changed) else { continue }
                guard ProviderBudget.shared.request(.vision) == .allow else { continue }
                live.sendVideoFrame(jpeg: frame.jpeg)
                ProviderBudget.shared.finish(key: nil)
            }
        }
    }

    func stopVisualFeed() { visualFeedTask?.cancel(); visualFeedTask = nil }

    struct MaskedFrame { let jpeg: Data; let grid: [UInt8]; let w: Int; let h: Int }

    /// Snapshot the web view at ≤768 px wide, black out sensitive inputs, encode JPEG q=0.5.
    static func captureMasked(_ web: WKWebView) async -> MaskedFrame? {
        guard web.bounds.width > 50, web.bounds.height > 50 else { return nil }
        let rects = (try? await web.evaluateJavaScript(visualMaskJS)) as? [[Double]]
        guard let rects else { return nil }   // cannot determine sensitive regions → suppress
        let cfg = WKSnapshotConfiguration()
        cfg.snapshotWidth = NSNumber(value: Double(min(768, web.bounds.width)))
        guard let img = try? await web.takeSnapshot(configuration: cfg),
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width, h = cg.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = Double(w) / Double(web.bounds.width), sy = Double(h) / Double(web.bounds.height)
        ctx.setFillColor(NSColor.black.cgColor)
        for r in rects where r.count == 4 {
            // CG origin is bottom-left.
            ctx.fill(CGRect(x: r[0] * sx - 4, y: Double(h) - (r[1] + r[3]) * sy - 4, width: r[2] * sx + 8, height: r[3] * sy + 8))
        }
        guard let masked = ctx.makeImage(), let data = ctx.data else { return nil }
        let grid = FrameGate.grid(bytes: UnsafeRawPointer(data), width: w, height: h, bytesPerRow: ctx.bytesPerRow)
        let rep = NSBitmapImageRep(cgImage: masked)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.5]) else { return nil }
        return MaskedFrame(jpeg: jpeg, grid: grid, w: w, h: h)
    }
}

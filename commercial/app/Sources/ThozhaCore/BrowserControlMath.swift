import Foundation

/// Pure decision logic behind `browser_control` scroll, zoom, downloads and wait_for, so it can be tested without a web view.
public enum BrowserControlMath {
    /// Window numbers: 1 is the main window; extra windows are 2...(extraCount+1). Returns the index into the extra-window list, or nil.
    public static func extraWindowIndex(_ n: Int, extraCount: Int) -> Int? {
        guard n >= 2, n - 2 < extraCount else { return nil }
        return n - 2
    }
    public struct ScrollPlan: Equatable, Sendable { public var js: String; public var dx: Double; public var dy: Double }

    /// `page` is the visible height in CSS px. Default step is 60% of a page; an explicit amount is clamped to 20,000 px.
    public static func scrollPlan(direction: String, to: String, amount: Double?, page: Double) -> ScrollPlan {
        if to == "top" { return ScrollPlan(js: "window.scrollTo({top:0})", dx: 0, dy: 0) }
        if to == "bottom" { return ScrollPlan(js: "window.scrollTo({top:document.documentElement.scrollHeight})", dx: 0, dy: 0) }
        let raw = amount ?? (max(page, 100) * 0.6)
        let mag = min(abs(raw.isFinite ? raw : 0), 20_000)
        let d = direction.lowercased()
        let dx = d == "left" ? -mag : d == "right" ? mag : 0
        let dy = d == "up" ? -mag : (d == "down" || d.isEmpty) ? mag : 0
        return ScrollPlan(js: "window.scrollBy(\(Int(dx)),\(Int(dy)))", dx: dx, dy: dy)
    }

    /// Zoom: explicit level wins, otherwise a 0.1 step in/out or reset. Always clamped to 0.3...3.
    /// JSON-encoded JavaScript string literal (safe for untrusted text).
    public static func jsString(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [s])).flatMap { d -> String? in
            let a = String(decoding: d, as: UTF8.self); return String(a.dropFirst().dropLast())
        } ?? "\"\""
    }

    public static func zoomLevel(current: Double, level: Double?, direction: String?) -> Double {
        let raw: Double
        if let l = level, l.isFinite { raw = l }
        else if direction == "out" { raw = current - 0.1 }
        else if direction == "reset" { raw = 1 }
        else { raw = current + 0.1 }
        return min(max((raw * 100).rounded() / 100, 0.3), 3)
    }

    /// wait_for: settled when not loading; with text, the label must also appear in the local context.
    public enum WaitState: Equatable, Sendable { case waiting, settled, found }
    public static func waitState(loading: Bool, want: String, labels: [String]) -> WaitState {
        if loading { return .waiting }
        let w = want.lowercased()
        if w.isEmpty { return .settled }
        return labels.contains { $0.lowercased().contains(w) } ? .found : .waiting
    }
    public static func waitLimit(_ requested: Double?) -> Double { min(max(requested ?? 8, 1), 30) }

    /// Download ops: only known verbs are accepted.
    public static func downloadOp(_ raw: String?) -> String { ["cancel", "retry"].contains((raw ?? "").lowercased()) ? raw!.lowercased() : "status" }
}

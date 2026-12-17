import Foundation

/// Pure model behind the independent in-browser AI cursor. It only ever reflects events that the execution layer
/// reports as having happened (`executed`), never planned or failed ones. Rendering lives in the native overlay.
public final class AgentCursorModel: @unchecked Sendable {
    public enum Pulse: String, Sendable { case none, click, doubleClick, rightClick, type, scroll, drag, hover }

    public struct Cursor: Equatable, Sendable {
        public var agent: String
        public var tab: String
        /// Position in page CSS pixels (the overlay converts using zoom and the web view's frame).
        public var x: Double, y: Double
        public var rect: [Double]
        public var pulse: Pulse
        public var pulseSeq: Int
        public var lastActive: TimeInterval
        public var colorIndex: Int
    }

    public static let idleHide: TimeInterval = 2.5
    public static let maxAgents = 6

    private let lock = NSLock()
    private var cursors: [String: Cursor] = [:]
    private var order: [String] = []
    private var _visible = true
    private var _reducedMotion = false
    public var onChange: (@Sendable () -> Void)?

    public init() {}
    public static let shared = AgentCursorModel()

    public var enabled: Bool { get { lock.withLock { _visible } } set { lock.withLock { _visible = newValue; if !newValue { cursors.removeAll(); order.removeAll() } }; onChange?() } }
    public var reducedMotion: Bool { get { lock.withLock { _reducedMotion } } set { lock.withLock { _reducedMotion = newValue }; onChange?() } }

    private func color(for agent: String) -> Int {
        if let i = order.firstIndex(of: agent) { return i }
        if order.count >= Self.maxAgents { let old = order.removeFirst(); cursors[old] = nil }
        order.append(agent); return order.count - 1
    }

    /// The execution layer is about to act on a real, measured target: glide there and highlight it.
    public func target(agent: String, tab: String, x: Double, y: Double, rect: [Double] = [], now: TimeInterval = Date().timeIntervalSince1970) {
        guard x.isFinite, y.isFinite else { return }
        let changed: Bool = lock.withLock {
            guard _visible else { return false }
            var c = cursors[agent] ?? Cursor(agent: agent, tab: tab, x: x, y: y, rect: [], pulse: .none, pulseSeq: 0, lastActive: now, colorIndex: color(for: agent))
            c.tab = tab; c.x = x; c.y = y; c.rect = rect.count == 4 ? rect : []; c.lastActive = now
            cursors[agent] = c; return true
        }
        if changed { onChange?() }
    }

    /// The action actually ran (a step reported success or a verified outcome). Failed/blocked attempts must never call this.
    public func executed(agent: String, _ pulse: Pulse, now: TimeInterval = Date().timeIntervalSince1970) {
        let changed: Bool = lock.withLock {
            guard _visible, var c = cursors[agent] else { return false }
            c.pulse = pulse; c.pulseSeq += 1; c.lastActive = now; cursors[agent] = c; return true
        }
        if changed { onChange?() }
    }

    /// Visible cursors for a tab; idle ones fade out, so nothing animates or paints while the agents are idle.
    public func visible(tab: String, now: TimeInterval = Date().timeIntervalSince1970) -> [Cursor] {
        lock.withLock {
            guard _visible else { return [] }
            return cursors.values.filter { $0.tab == tab && now - $0.lastActive < Self.idleHide }.sorted { $0.colorIndex < $1.colorIndex }
        }
    }
    public func hasActive(now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        lock.withLock { _visible && cursors.values.contains { now - $0.lastActive < Self.idleHide } }
    }
    public func clear(agent: String? = nil) {
        lock.withLock { if let a = agent { cursors[a] = nil; order.removeAll { $0 == a } } else { cursors.removeAll(); order.removeAll() } }
        onChange?()
    }
    public func clear(tab: String) {
        lock.withLock { for (k, v) in cursors where v.tab == tab { cursors[k] = nil; order.removeAll { $0 == k } } }
        onChange?()
    }

    /// Page CSS pixels to view points: zoom scales, the web view's frame offsets (split views, resizing).
    public static func viewPoint(x: Double, y: Double, zoom: Double, originX: Double, originY: Double) -> (Double, Double) {
        let z = zoom > 0 ? zoom : 1
        return (originX + x * z, originY + y * z)
    }

    public static func pulse(forKind k: String) -> Pulse {
        switch k {
        case "click": return .click
        case "double_click": return .doubleClick
        case "right_click": return .rightClick
        case "fill", "rich_text", "key", "shortcut", "select_option": return .type
        case "scroll_to": return .scroll
        case "drag": return .drag
        case "hover": return .hover
        default: return .click
        }
    }
}

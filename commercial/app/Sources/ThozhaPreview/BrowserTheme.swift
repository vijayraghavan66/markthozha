import SwiftUI
import AppKit

/// Browser design tokens (original): adaptive monochrome that follows the system light/dark appearance.
enum B {
    private static func dyn(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }
    private static func w(_ v: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(white: v, alpha: a) }

    static let bgNS = dyn(w(1), w(0.02))
    static let chromeNS = dyn(w(0.955), w(0.075))
    static let chrome2NS = dyn(w(0.91), w(0.12))
    static let bg = Color(nsColor: bgNS)
    static let chrome = Color(nsColor: chromeNS)
    static let chrome2 = Color(nsColor: chrome2NS)
    static let hairline = Color(nsColor: dyn(w(0, 0.09), w(1, 0.08)))
    static let text = Color(nsColor: dyn(w(0.09), NSColor(red: 0.95, green: 0.94, blue: 0.92, alpha: 1)))
    static let muted = Color(nsColor: dyn(w(0, 0.5), w(1, 0.55)))
    static let hover = Color(nsColor: dyn(w(0, 0.05), w(1, 0.05)))
    static let selected = Color(nsColor: dyn(w(0, 0.09), w(1, 0.10)))
    static let field = Color(nsColor: dyn(w(0, 0.06), w(1, 0.07)))
    static let accent = Color(nsColor: dyn(w(0.09), NSColor(red: 0.95, green: 0.94, blue: 0.92, alpha: 1)))
    static let onAccent = Color(nsColor: dyn(w(1), w(0.05)))
    static let ai = Color(red: 1.0, green: 0.72, blue: 0.30)

    /// Interruptible springs; re-targeting mid-flight keeps velocity.
    static let snappy = Animation.interpolatingSpring(stiffness: 420, damping: 36)
    static let smooth = Animation.interpolatingSpring(stiffness: 260, damping: 30)
}

struct BrowserButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration c: Configuration) -> some View {
        BrowserButtonLabel(label: c.label, pressed: c.isPressed, prominent: prominent)
    }
}
private struct BrowserButtonLabel<L: View>: View {
    let label: L; let pressed: Bool; let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(prominent ? B.accent : B.chrome2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .foregroundStyle(prominent ? B.onAccent : B.text)
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(enabled ? 1 : 0.35)
            .animation(B.snappy, value: pressed)
    }
}

/// Hover highlight that doesn't rebuild the parent.
struct HoverFill: ViewModifier {
    let selected: Bool
    @State private var hovering = false
    func body(content: Content) -> some View {
        content.background(selected ? B.selected : (hovering ? B.hover : .clear), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .onHover { h in withAnimation(B.snappy) { hovering = h } }
    }
}

/// Segmented Focus / Workspace / Intelligence control whose highlight morphs between segments.
struct ModeSwitcher: View {
    @Binding var mode: BrowserLayout
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(BrowserLayout.allCases, id: \.self) { l in
                Text(l.rawValue).font(.system(size: 11, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 4)
                    .foregroundStyle(mode == l ? B.text : B.muted)
                    .background { if mode == l { Capsule().fill(B.selected).matchedGeometryEffect(id: "mode", in: ns) } }
                    .contentShape(Capsule())
                    .onTapGesture { withAnimation(B.smooth) { mode = l } }
                    .accessibilityAddTraits(mode == l ? .isSelected : []).accessibilityLabel(l.rawValue)
            }
        }.padding(2).background(B.field, in: Capsule())
    }
}

/// Soft amber edge shown while the assistant is acting; static when Reduce Motion is on.
struct AIGlow: View {
    let active: Bool
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(B.ai.opacity(active ? (pulse && !reduce ? 0.7 : 0.35) : 0), lineWidth: 1.5)
            .shadow(color: B.ai.opacity(active ? 0.25 : 0), radius: 10)
            .allowsHitTesting(false)
            .animation(B.smooth, value: active)
            .onChange(of: active) { _, a in
                guard !reduce else { return }
                if a { withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { pulse = true } }
                else { withAnimation(.easeOut(duration: 0.2)) { pulse = false } }
            }
    }
}

import SwiftUI

/// Thozha design tokens (original). Pitch black, graphite, pearl, restrained amber.
enum T {
    static let black = Color(red: 0, green: 0, blue: 0)
    static let graphite = Color(red: 0.075, green: 0.078, blue: 0.086)
    static let graphite2 = Color(red: 0.12, green: 0.125, blue: 0.135)
    static let hairline = Color.white.opacity(0.08)
    static let pearl = Color(red: 0.95, green: 0.94, blue: 0.92)
    static let muted = Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.55)
    static let amber = Color(red: 1.0, green: 0.72, blue: 0.30)
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.38)
    static let ok = Color(red: 0.55, green: 0.85, blue: 0.62)

    static let space: CGFloat = 8
    static let radius: CGFloat = 10
    static let title = Font.system(size: 20, weight: .semibold, design: .default)
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 11, weight: .medium)
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    /// Pane / selection moves: critically damped spring so a re-target mid-flight keeps its velocity (interruptible).
    static let pane = Animation.interpolatingSpring(stiffness: 300, damping: 32)
}

/// Real RMS level meter (no decorative animation).
struct LevelBar: View {
    let level: Float
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(T.graphite2)
                Capsule().fill(T.pearl.opacity(0.85)).frame(width: g.size.width * CGFloat(min(1, sqrt(Double(level)) * 2.2)))
            }
        }.frame(width: 90, height: 5)
    }
}

struct SectionHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.2).foregroundStyle(T.muted)
    }
}

struct PearlButton: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        PearlLabel(label: configuration.label, pressed: configuration.isPressed, prominent: prominent)
    }
}

struct PearlLabel<L: View>: View {
    let label: L; let pressed: Bool; let prominent: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(prominent ? T.pearl : T.graphite2, in: RoundedRectangle(cornerRadius: 7))
            .foregroundStyle(prominent ? T.black : T.pearl)
            .opacity(!enabled ? 0.35 : (pressed ? 0.7 : 1))
    }
}

func stateColour(_ s: String) -> Color {
    switch s { case "done": T.ok; case "failed", "interrupted": T.danger; case "running", "verifying": T.amber; default: T.muted }
}

/// "An agent is working" indicator. It breathes only while visible, and is static under Reduce Motion.
/// Opacity-only animation, so it never forces layout and costs no main-thread work while idle.
struct AgentActivityDot: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Circle().fill(T.amber).frame(width: 6, height: 6)
            .opacity(reduce ? 1 : (on ? 1 : 0.4))
            .onAppear { if !reduce { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { on = true } } }
            .onDisappear { on = false }
            .accessibilityLabel("Agent working")
    }
}

import SwiftUI

/// Thozha design tokens (original). Pitch black, graphite, pearl, restrained amber.
enum T {
    /// Appearance-adaptive colour: resolves per effective appearance (light/dark).
    static func dyn(_ dark: (CGFloat, CGFloat, CGFloat, CGFloat), _ light: (CGFloat, CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { ap in
            let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }
    static let black = dyn((0, 0, 0, 1), (0.965, 0.963, 0.957, 1))
    static let graphite = dyn((0.075, 0.078, 0.086, 1), (0.925, 0.922, 0.914, 1))
    static let graphite2 = dyn((0.12, 0.125, 0.135, 1), (0.875, 0.872, 0.864, 1))
    /// Adaptive neutral overlay (white wash in dark, black wash in light).
    static func wash(_ a: Double) -> Color { dyn((1, 1, 1, CGFloat(a)), (0, 0, 0, CGFloat(a))) }
    static let hairline = dyn((1, 1, 1, 0.08), (0, 0, 0, 0.10))
    static let pearl = dyn((0.95, 0.94, 0.92, 1), (0.09, 0.09, 0.10, 1))
    static let muted = dyn((0.95, 0.94, 0.92, 0.55), (0.09, 0.09, 0.10, 0.58))
    static let amber = dyn((1.0, 0.72, 0.30, 1), (0.74, 0.44, 0.02, 1))
    static let danger = dyn((1.0, 0.42, 0.38, 1), (0.78, 0.18, 0.14, 1))
    static let ok = dyn((0.55, 0.85, 0.62, 1), (0.15, 0.50, 0.26, 1))
    static let space: CGFloat = 8
    static let radius: CGFloat = 10
    static let title = Font.system(size: 20, weight: .semibold, design: .default)
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 11, weight: .medium)
    // Type scale: every surface draws from these nine steps instead of ad-hoc sizes.
    static let display = Font.system(size: 28, weight: .semibold, design: .rounded)
    static let headlineLarge = Font.system(size: 14, weight: .semibold)
    static let headline = Font.system(size: 13, weight: .semibold)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let callout = Font.system(size: 12)
    static let calloutMedium = Font.system(size: 12, weight: .medium)
    static let calloutStrong = Font.system(size: 12, weight: .semibold)
    static let subhead = Font.system(size: 11)
    static let label = Font.system(size: 11, weight: .semibold)
    static let footnote = Font.system(size: 10)
    static let footnoteStrong = Font.system(size: 10, weight: .semibold)
    static let micro = Font.system(size: 9, weight: .bold)
    static let mono = Font.system(size: 11, design: .monospaced)
    static let monoBody = Font.system(size: 12, design: .monospaced)
    // Spacing scale (4-pt grid) and geometry.
    static let s1: CGFloat = 4, s2: CGFloat = 8, s3: CGFloat = 12, s4: CGFloat = 16, s6: CGFloat = 24
    static let cardRadius: CGFloat = 11
    /// Content morphs (in-place swaps, island expand): slightly softer spring than T.spring.
    static let morph = Animation.spring(response: 0.46, dampingFraction: 0.86)
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82)
    /// Pane / selection moves: critically damped spring so a re-target mid-flight keeps its velocity (interruptible).
    static let pane = Animation.interpolatingSpring(stiffness: 300, damping: 32)
}

extension View {
    /// Applies an animation unless Reduce Motion is on. One place so every surface behaves the same.
    func motion<V: Equatable>(_ animation: Animation = T.spring, value: V) -> some View {
        modifier(MotionModifier(animation: animation, value: value))
    }
    /// Standard card surface used by Settings, Memory and Activity.
    func card(padding: CGFloat = 12) -> some View {
        self.padding(padding)
            .background(LinearGradient(colors: [T.graphite2.opacity(0.70), T.graphite2.opacity(0.45)], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: T.cardRadius + 3, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: T.cardRadius + 3, style: .continuous).strokeBorder(T.hairline))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

extension View {
    /// Elevated glass surface: native vibrancy material, hairline rim, soft ambient shadow.
    /// Falls back to an opaque tint when Reduce Transparency is on.
    func glassSurface(radius: CGFloat = 16, elevation: CGFloat = 1) -> some View {
        modifier(GlassSurface(radius: radius, elevation: elevation))
    }
}

private struct GlassSurface: ViewModifier {
    let radius: CGFloat; let elevation: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if reduceTransparency { shape.fill(T.graphite) }
                else { shape.fill(.regularMaterial).overlay(shape.fill(T.graphite.opacity(scheme == .dark ? 0.35 : 0.15))) }
            }
            .overlay(shape.strokeBorder(LinearGradient(colors: [T.wash(0.14), T.wash(0.04)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
            .shadow(color: .black.opacity(scheme == .dark ? 0.45 : 0.10), radius: 18 * elevation, y: 8 * elevation)
    }
}

/// Sidebar navigation row with a shared sliding selection pill.
struct NavRow: View {
    let title: String, icon: String, selected: Bool
    var badge: Bool = false
    let ns: Namespace.ID
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .frame(width: 18).foregroundStyle(selected ? T.pearl : T.muted)
                Text(title).font(selected ? T.bodyMedium : T.body).foregroundStyle(selected ? T.pearl : T.pearl.opacity(0.72))
                Spacer(minLength: 0)
                if badge { AgentActivityDot() }
            }
            .padding(.vertical, 6).padding(.horizontal, 10).contentShape(Rectangle())
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(T.wash(0.09))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(T.wash(0.06)))
                        .matchedGeometryEffect(id: "nav.sel", in: ns)
                } else if hover { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(T.wash(0.04)) }
            }
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Status capsule used in headers (provider, voice, running work).
struct HeaderChip: View {
    let text: String, icon: String
    var tint: Color = T.muted
    var body: some View {
        Label(text, systemImage: icon).font(T.caption).foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(tint == T.muted ? T.wash(0.05) : tint.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(T.wash(0.05)))
    }
}

private struct MotionModifier<V: Equatable>: ViewModifier {
    let animation: Animation; let value: V
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View { content.animation(reduce ? nil : animation, value: value) }
}

/// Small state capsule (e.g. "running", "paused"). Colour change cross-fades; no timers.
struct StateChip: View {
    let state: String
    var body: some View {
        Text(state).font(.system(size: 10, weight: .semibold)).foregroundStyle(stateColour(state))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(stateColour(state).opacity(0.14), in: Capsule())
            .motion(.easeOut(duration: 0.18), value: state)
    }
}

/// Page title block used consistently across Memory, Activity and Settings.
struct PageHeader: View {
    let title: String; var subtitle: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(T.title)
            if let subtitle { Text(subtitle).font(T.caption).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// Premium page scaffold shared by Activity, Memory, Projects and Settings content:
/// large rounded title with icon, subtitle, trailing actions, then content on the app canvas.
struct PageScaffold<Actions: View, Content: View>: View {
    let icon: String, title: String
    var subtitle: String? = nil
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(T.wash(0.06))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(T.wash(0.08)))
                    Image(systemName: icon).font(.system(size: 16, weight: .medium)).foregroundStyle(T.pearl)
                }.frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 22, weight: .semibold, design: .rounded))
                    if let subtitle { Text(subtitle).font(T.callout).foregroundStyle(T.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) { actions() }
            }
            .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 18)
            content()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PageCanvas())
    }
}

/// App canvas: flat base with a faint top light so glass surfaces read with depth. Static (no cost while idle).
struct PageCanvas: View {
    var body: some View {
        ZStack {
            T.black
            LinearGradient(colors: [T.wash(0.035), .clear], startPoint: .top, endPoint: .center)
        }.ignoresSafeArea()
    }
}

/// Selectable list row on glass: hover wash, selected rim, no layout-driving animation.
struct GlassRow<Content: View>: View {
    let selected: Bool
    @ViewBuilder var content: () -> Content
    @State private var hover = false
    var body: some View {
        content()
            .padding(.vertical, 10).padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? T.wash(0.09) : (hover ? T.wash(0.045) : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? T.wash(0.10) : .clear))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.14), value: hover)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Compact metric tile (real counts only).
struct StatTile: View {
    let value: String, label: String
    var tint: Color = T.pearl
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 20, weight: .semibold, design: .rounded)).foregroundStyle(tint).monospacedDigit()
                .contentTransition(.numericText())
            Text(label).font(T.footnote).foregroundStyle(T.muted)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minWidth: 96, alignment: .leading)
        .glassSurface(radius: 12, elevation: 0.3)
        .accessibilityElement(children: .combine)
    }
}

/// Search field styled for glass toolbars.
struct GlassSearchField: View {
    let prompt: String
    @Binding var text: String
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(T.subhead).foregroundStyle(T.muted)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(T.callout)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(T.muted) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(T.wash(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(T.wash(0.06)))
    }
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
        Text(text.uppercased()).font(T.footnoteStrong).tracking(1.2).foregroundStyle(T.muted)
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
        label.font(T.calloutMedium)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(prominent ? T.pearl : T.graphite2, in: RoundedRectangle(cornerRadius: 7))
            .foregroundStyle(prominent ? T.black : T.pearl)
            .scaleEffect(pressed ? 0.97 : 1)
            .opacity(!enabled ? 0.35 : (pressed ? 0.75 : 1))
            .animation(.easeOut(duration: 0.12), value: pressed)   // re-targets instantly if released mid-press
    }
}

func stateColour(_ s: String) -> Color {
    switch s { case "done": T.ok; case "failed", "interrupted": T.danger; case "running", "verifying": T.amber; default: T.muted }
}

/// Calm empty state: icon, one line of guidance, optional action. Static, so it costs nothing while idle.
struct EmptyState: View {
    let icon: String, title: String, detail: String
    var action: (label: String, run: () -> Void)? = nil
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 26, weight: .light)).foregroundStyle(T.muted)
            Text(title).font(T.headlineLarge)
            Text(detail).font(T.caption).foregroundStyle(T.muted).multilineTextAlignment(.center).frame(maxWidth: 280)
            if let a = action { Button(a.label, action: a.run).buttonStyle(PearlButton()).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity).padding(40)
        .accessibilityElement(children: .combine)
    }
}

/// Unobtrusive error with a recovery action. Fades in only; no layout-driving animation.
struct ErrorNotice: View {
    let message: String
    var retry: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(T.danger)
            Text(message).font(T.caption).foregroundStyle(T.pearl.opacity(0.85)).lineLimit(3)
            Spacer(minLength: 0)
            if let retry { Button("Try again", action: retry).buttonStyle(PearlButton()) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(T.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(T.danger.opacity(0.3)))
        .transition(reduce ? .identity : .opacity)
        .accessibilityElement(children: .combine)
    }
}

/// Skeleton shimmer substitute: a static placeholder bar (no timers) while content loads.
struct LoadingLine: View {
    var width: CGFloat = 160
    var body: some View {
        Capsule().fill(T.graphite2).frame(width: width, height: 8).accessibilityLabel("Loading")
    }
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

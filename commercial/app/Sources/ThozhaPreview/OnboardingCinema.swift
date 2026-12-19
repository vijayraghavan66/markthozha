import SwiftUI
import ThozhaCore

extension Notification.Name {
    /// Posted when onboarding completes so the island can greet the user.
    static let thozhaActivated = Notification.Name("thozha.activated")
}

/// First-launch brand reveal: the name resolves out of wide tracking while a light
/// line sweeps across. ~2.6 s, skippable with any click or key, never shown with
/// Reduce Motion or when resuming an interrupted setup.
struct BrandIntro: View {
    let name: String
    @Binding var reveal: Double
    let done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dismissed = false
    private func finish() {
        guard !dismissed else { return }
        dismissed = true
        done()
    }
    var body: some View {
        ZStack {
            Color.black.opacity(1 - reveal * 0.66).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
            RadialGradient(colors: [T.amber.opacity(0.18 * reveal), .clear], center: .center,
                           startRadius: 18, endRadius: 440)
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
            VStack(spacing: 18) {
                Text(name.uppercased())
                    .font(.system(size: 46, weight: .ultraLight, design: .default))
                    .tracking(14 + (1 - reveal) * 28)
                    .foregroundStyle(T.pearl)
                    .opacity(reveal)
                    .blur(radius: (1 - reveal) * 12)
                    .accessibilityAddTraits(.isHeader)
                Capsule().fill(LinearGradient(colors: [.clear, T.amber.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing))
                    .frame(width: 260 * reveal, height: 1)
                Text("A personal intelligence, coming online.")
                    .font(.system(size: 13, weight: .regular)).foregroundStyle(T.muted)
                    .opacity(max(0, (reveal - 0.28) / 0.72))
            }
            VStack {
                HStack { Spacer(); Button("Skip intro") { reveal = 1; finish() }.buttonStyle(.plain).foregroundStyle(T.muted).font(T.caption).keyboardShortcut(.escape) }
                Spacer()
            }.padding(28)
        }
        .onAppear {
            guard !reduceMotion else { reveal = 1; finish(); return }
            reveal = 0
            withAnimation(.easeInOut(duration: 2.1)) { reveal = 1 }
            // The visual reveal is not initialization progress; setup remains live underneath.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.15) { finish() }
        }
    }
}

/// Cloud / Hybrid / Offline as three plain-language cards instead of a segmented control.
struct ModeCards: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func blurb(_ mode: OperatingMode) -> (String, String) {
        switch mode {
        case .cloud: ("cloud", "Smartest. Uses your Gemini and Codex accounts.")
        case .hybrid: ("circle.lefthalf.filled", "Cloud thinking, screens stay on this Mac.")
        case .offline: ("lock.laptopcomputer", "Nothing leaves this Mac. No live voice.")
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("HOW SHOULD IT THINK?").font(T.footnoteStrong).tracking(1.6).foregroundStyle(T.muted)
            HStack(spacing: 8) {
                ForEach(OperatingMode.allCases, id: \.self) { mode in
                    let sel = m.operatingMode == mode, b = blurb(mode)
                    Button { withAnimation(reduceMotion ? nil : T.pane) { m.setOperatingMode(mode) } } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: b.0).font(.system(size: 15, weight: .medium))
                            Text(mode.displayName).font(T.headline)
                            Text(b.1).font(T.footnote).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading).padding(12)
                        .background(T.pearl.opacity(sel ? 0.12 : 0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(T.pearl.opacity(sel ? 0.5 : 0.06), lineWidth: 1))
                        .scaleEffect(sel && !reduceMotion ? 1.0 : 0.985)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(T.pearl)
                    .accessibilityLabel("\(mode.displayName). \(b.1)")
                    .accessibilityAddTraits(sel ? .isSelected : [])
                }
            }
            Text(m.operatingMode.limitation).font(T.caption).foregroundStyle(T.muted)
        }
    }
}

/// Real speaker test on the Voice step: plays the local tone and asks for confirmation.
struct SpeakerTestRow: View {
    @EnvironmentObject var m: AppModel
    @State private var note: String?
    var body: some View {
        HStack(spacing: 10) {
            Button(m.speakerTesting ? "Playing…" : "Test speaker") { Task { note = await m.playSpeakerTest() } }
                .buttonStyle(PearlButton()).disabled(m.speakerTesting)
            if note != nil && !m.speakerTesting {
                if m.speakerHeard { StatusPill(text: "Heard", tone: .ok) }
                else { Button("I heard it") { m.speakerHeard = true }.buttonStyle(.plain).font(T.caption).foregroundStyle(T.pearl) }
            }
            if let note { Text(note).font(T.caption).foregroundStyle(T.muted).lineLimit(1) }
        }
    }
}

/// Final activation: each line reflects a real verified fact and lights up in turn.
struct ActivationSequence: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = 0
    var body: some View {
        let lines = SetupScan.activationLines(m.setupEnvironment, capabilities: m.config.selectedCapabilities, mode: m.operatingMode)
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                HStack(spacing: 10) {
                    Circle().fill(l.online ? T.ok : T.amber).frame(width: 7, height: 7)
                        .shadow(color: (l.online ? T.ok : T.amber).opacity(i < lit ? 0.8 : 0), radius: 6)
                    Text(l.text).font(T.bodyMedium).foregroundStyle(l.online ? T.pearl : T.muted)
                }
                .opacity(i < lit ? 1 : 0.15)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .background(T.pearl.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear {
            if reduceMotion { lit = lines.count; return }
            for i in 0..<lines.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2 + Double(i) * 0.28) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { lit = i + 1 }
                }
            }
        }
    }
}

/// Readiness ring summarizing required items for the welcome scan.
struct ReadinessRing: View {
    let readiness: ScanReadiness
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Circle().stroke(T.pearl.opacity(0.08), lineWidth: 3)
            Circle().trim(from: 0, to: readiness.fraction)
                .stroke(T.pearl, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .spring(response: 0.9, dampingFraction: 0.85), value: readiness.fraction)
            Text("\(readiness.requiredReady)/\(readiness.requiredTotal)").font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .frame(width: 34, height: 34)
        .accessibilityLabel("\(readiness.requiredReady) of \(readiness.requiredTotal) required items ready")
    }
}

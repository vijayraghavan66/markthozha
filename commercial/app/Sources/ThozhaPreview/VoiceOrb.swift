import SwiftUI
import ThozhaCore

extension AppModel {
    /// Single source of truth for every voice surface.
    var voicePhase: VoicePhase {
        _ = revision
        return VoicePhase.derive(voiceOn: voiceOn, status: voiceStatus, error: voiceError,
                                 speaking: voice.isSpeaking, executing: tasks.agentsWorking,
                                 interruptedRecently: lastVoiceInterruptAt.map { Date().timeIntervalSince($0) < 1.5 } ?? false)
    }
}

/// Minimal voice orb. Level-driven phases follow real audio only; ambient phases use one
/// low-rate timeline that is paused whenever the phase does not need it or Reduce Motion is on.
struct VoiceOrb: View {
    @ObservedObject var levels: AudioLevels
    let phase: VoicePhase
    var size: CGFloat = 30
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    private var tint: Color {
        switch phase {
        case .error: return T.danger
        case .executing: return T.amber
        case .reconnecting: return T.amber
        default: return T.pearl
        }
    }

    var body: some View {
        ZStack {
            if phase.ambient && !reduceMotion {
                // Render-server breathing (Core Animation interpolates at the display's native rate);
                // replaces a 30 Hz TimelineView that rebuilt this body every frame.
                AmbientOrbPulse(period: phase == .executing ? 0.78 : 1.3) { scale in orb(scale: scale) }.id(phase)
            } else if phase.levelDriven {
                let l = CGFloat(min(1, sqrt(Double(levels.peak)) * 2.2))
                orb(scale: reduceMotion ? 1 : 0.9 + 0.2 * l)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: l)
            } else {
                orb(scale: 1)
            }
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : T.spring, value: phase)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Voice")
        .accessibilityValue(phase.label)
    }

    private func orb(scale: CGFloat) -> some View {
        ZStack {
            Circle().fill(tint.opacity(phase == .idle ? 0.12 : 0.9))
            if phase == .idle { Image(systemName: "mic").font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(T.pearl) }
            else if phase == .error { Image(systemName: "exclamationmark").font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(T.black) }
        }
        .scaleEffect(scale)
    }
}

enum VoiceRecoveryUI {
    static func title(_ plan: VoiceRecoveryPlan?) -> String {
        switch plan?.action {
        case .openMicrophoneSettings: return "Open Settings"
        case .switchProvider: return "Provider Settings"
        case .checkNetwork: return "Retry"
        default: return "Retry"
        }
    }
}

/// Real task progress with the controls valid for its state; shared by the island and main window.
/// Every button calls the same production handler the Activity view uses.
struct TaskControlStrip: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var rt = Beta2Runtime.shared
    let progress: VoiceTaskProgress
    var body: some View {
        HStack(spacing: 8) {
            if progress.paused || progress.needsApproval {
                Image(systemName: progress.needsApproval ? "exclamationmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(T.amber).font(.system(size: 11))
            } else {
                ProgressView().controlSize(.mini)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(progress.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
                Text(progress.summary).font(.system(size: 10)).foregroundStyle(T.muted).contentTransition(.opacity)
            }
            Spacer(minLength: 4)
            ForEach(progress.controls.filter { $0 != "approve" && $0 != "deny" || rt.pendingApproval?.task == progress.taskID }, id: \.self) { c in
                Button { act(c) } label: { Image(systemName: icon(c)).font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(c == "stop" || c == "deny" ? T.danger : T.pearl)
                    .help(c.capitalized).accessibilityLabel("\(c.capitalized) task")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(T.graphite2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(progress.title), \(progress.summary)")
    }
    func icon(_ c: String) -> String {
        switch c { case "pause": "pause.fill"; case "resume": "play.fill"; case "approve": "checkmark"; case "deny": "xmark"; default: "stop.fill" }
    }
    func act(_ c: String) {
        switch c {
        case "pause": m.pause(progress.taskID)
        case "resume": m.resume(progress.taskID)
        case "approve": rt.approvePending(m)
        case "deny": rt.denyPending(m)
        default: m.cancel(progress.taskID); m.refresh()
        }
    }
}

/// Voice status line with retry for recoverable failures; used by the main window and browser.
struct VoiceStatusLine: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        let phase = m.voicePhase
        HStack(spacing: 8) {
            if m.voiceOn { LiveLevelBar(levels: m.levels) }
            if let err = m.voiceError, phase == .error || !m.voiceOn {
                Text(m.voiceRecovery?.message ?? err).font(T.caption).foregroundStyle(T.danger).lineLimit(2)
                    .help(err)
                Button(VoiceRecoveryUI.title(m.voiceRecovery)) { m.performVoiceRecovery() }
                    .buttonStyle(.plain).font(T.caption).foregroundStyle(T.amber)
            } else {
                Text(m.voiceOn ? phase.label : "Return to send · ⇧Return for a new line · mic button to talk")
                    .font(T.caption).foregroundStyle(T.muted).contentTransition(.opacity)
                if m.voiceOn, let p = ExecutionProgress.line(from: m.tasks.running) {
                    Text("· \(p.surface): \(p.text)\(p.running > 1 ? " (+\(p.running - 1))" : "")")
                        .font(T.caption).foregroundStyle(T.amber).lineLimit(1).contentTransition(.opacity)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: phase)
    }
}

/// Repeating scale pulse driven by a single `repeatForever` animation (no per-frame body work).
private struct AmbientOrbPulse<Content: View>: View {
    let period: Double
    @ViewBuilder let content: (CGFloat) -> Content
    @State private var up = false
    var body: some View {
        content(up ? 1.0 : 0.86)
            .onAppear { withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) { up = true } }
            .onDisappear { up = false }
    }
}

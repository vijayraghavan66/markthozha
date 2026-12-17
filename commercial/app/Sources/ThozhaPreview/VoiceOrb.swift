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
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                    let p = 0.5 + 0.5 * sin(ctx.date.timeIntervalSinceReferenceDate * (phase == .executing ? 4 : 2.4))
                    orb(scale: 0.86 + 0.14 * p)
                }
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

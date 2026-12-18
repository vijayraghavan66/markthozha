import SwiftUI
import ThozhaCore

extension AppModel {
    /// Live snapshot of what is already configured on this Mac. Every field comes
    /// from real state: cached Keychain presence, TCC status, CoreAudio and the
    /// session's verified provider results. Nothing is assumed.
    var setupEnvironment: SetupEnvironment {
        var e = SetupEnvironment()
        e.geminiKeyPresent = hasGeminiKey
        e.geminiVerified = verified["key.gemini"] == "ok" && config.geminiFreeTierConfirmed == true
        e.reasoningReady = reasoningReady
        e.codexSignedIn = verified["cli.openai"] == "ok"
        e.accessibilityGranted = permissions.accessibility == .granted
        e.automationGranted = permissions.automation == .granted
        e.microphoneGranted = permissions.microphone == .granted
        e.hasInputDevice = AudioDevices.defaultID(input: true) != nil
        e.hasOutputDevice = AudioDevices.defaultID(input: false) != nil
        return e
    }
}

/// Welcome-screen system scan: shows what was detected, separating what's
/// required for the chosen capabilities from what's optional.
struct SetupScanPanel: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = 0

    var body: some View {
        let items = SetupScan.items(m.setupEnvironment, capabilities: m.config.selectedCapabilities, mode: m.operatingMode)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("WHAT'S ALREADY ON THIS MAC").font(.system(size: 10, weight: .bold)).tracking(1.6).foregroundStyle(T.muted)
                Spacer()
                ReadinessRing(readiness: SetupScan.readiness(items))
            }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                HStack(spacing: 10) {
                    Image(systemName: item.ready ? "checkmark.circle.fill" : (item.kind == .required ? "circle.dashed" : "circle"))
                        .foregroundStyle(item.ready ? T.pearl : T.muted)
                        .font(.system(size: 13, weight: .semibold))
                    Text(item.title).font(.system(size: 13, weight: .semibold))
                    Text(item.kind == .required ? "Required" : "Optional")
                        .font(.system(size: 9.5, weight: .semibold)).tracking(0.8)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(T.pearl.opacity(item.kind == .required ? 0.12 : 0.05), in: Capsule())
                        .foregroundStyle(item.kind == .required ? T.pearl : T.muted)
                    Spacer(minLength: 8)
                    Text(item.detail).font(T.caption).foregroundStyle(T.muted).lineLimit(1)
                }
                .opacity(i < revealed ? 1 : 0)
                .offset(y: i < revealed ? 0 : 6)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.title), \(item.kind == .required ? "required" : "optional"), \(item.ready ? "ready" : item.detail)")
            }
        }
        .padding(14)
        .background(T.pearl.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onAppear {
            m.permissions.refresh()
            if reduceMotion { revealed = items.count; return }
            for i in 0..<items.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25 + Double(i) * 0.12) {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { revealed = i + 1 }
                }
            }
        }
    }
}

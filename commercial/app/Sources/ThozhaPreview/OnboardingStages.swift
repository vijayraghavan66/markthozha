import SwiftUI
import AppKit
import ThozhaCore

// Redesigned onboarding stage bodies. All state shown here is read from real
// sources (TCC, CoreAudio meters, Keychain, provider responses); nothing is simulated.

/// Shared stage-row surface so every onboarding screen uses one geometry.
struct StageRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    var emphasized = false
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .frame(width: 34, height: 34)
                .background(T.pearl.opacity(emphasized ? 0.12 : 0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(T.headline)
                Text(detail).font(T.caption).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(T.pearl.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

// MARK: Permissions

struct OnboardingPermissions: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var p: Permissions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showOptional = false

    func state(_ x: OnboardingPermission) -> Permissions.State {
        switch x {
        case .accessibility: p.accessibility; case .microphone: p.microphone; case .automation: p.automation
        case .notifications: p.notifications; case .screenRecording: p.screenRecording
        }
    }
    func request(_ x: OnboardingPermission) {
        switch x {
        case .accessibility: p.requestAccessibility(); p.openSettings("Privacy_Accessibility")
        case .microphone: p.microphone == .denied ? p.openSettings("Privacy_Microphone") : p.requestMicrophone()
        case .automation: p.automation == .denied ? p.openSettings("Privacy_Automation") : p.requestAutomation()
        case .notifications: p.requestNotifications()
        case .screenRecording: p.requestScreenRecording(); p.openSettings("Privacy_ScreenCapture")
        }
    }
    var plan: PermissionPlan {
        PermissionPlan.make(capabilities: m.config.selectedCapabilities,
                            granted: Set(OnboardingPermission.allCases.filter { state($0) == .granted }))
    }

    var body: some View {
        let plan = plan
        VStack(alignment: .leading, spacing: 10) {
            if plan.required.isEmpty {
                Text("Nothing is required for the features you chose.").font(T.caption).foregroundStyle(T.muted)
            } else {
                HStack {
                    Text("NEEDED FOR WHAT YOU CHOSE").font(T.footnoteStrong).tracking(1.6).foregroundStyle(T.muted)
                    Spacer()
                    Text("\(plan.grantedRequired) of \(plan.required.count)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(plan.allRequiredGranted ? T.ok : T.muted)
                        .contentTransition(.numericText())
                }
                ForEach(plan.required) { row($0, required: true) }
            }
            Button { withAnimation(reduceMotion ? nil : T.spring) { showOptional.toggle() } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(showOptional ? 90 : 0)).font(T.micro)
                    Text("Optional (\(plan.optional.count))").font(T.footnoteStrong).tracking(1.6)
                }.foregroundStyle(T.muted)
            }.buttonStyle(.plain).padding(.top, 4)
            .accessibilityLabel(showOptional ? "Hide optional permissions" : "Show optional permissions")
            if showOptional { ForEach(plan.optional) { row($0, required: false) }.transition(.opacity) }
            if [p.accessibility, p.automation, p.microphone, p.screenRecording].contains(.denied) {
                Text("Turned something off? Switch it on in System Settings and come back. \(m.assistantName) notices on its own, no restart needed.")
                    .font(T.caption).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(reduceMotion ? nil : T.spring, value: plan)
        .onAppear { p.refresh(); showOptional = plan.required.isEmpty }
        .onReceive(Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()) { _ in p.refresh() }
    }

    func row(_ x: OnboardingPermission, required: Bool) -> some View {
        let s = state(x)
        return StageRow(symbol: x.symbol, title: x.title, detail: x.detail, emphasized: s == .granted) {
            if s == .granted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(T.ok).font(.system(size: 16))
                    .transition(.scale.combined(with: .opacity)).accessibilityLabel("Allowed")
            } else {
                Button(s == .denied ? "Open Settings" : "Allow") { request(x) }
                    .buttonStyle(PearlButton(prominent: required))
                    .accessibilityLabel("\(s == .denied ? "Open Settings for" : "Allow") \(x.title)")
            }
        }
    }
}

// MARK: Interactive audio check

struct AudioCheckCard: View {
    @EnvironmentObject var m: AppModel
    @State private var speakerNote: String?

    var micVerified: Bool { m.verified["setup.microphone"] == "ok" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SOUND CHECK").font(T.footnoteStrong).tracking(1.6).foregroundStyle(T.muted)
                Spacer()
                let done = AudioCheckProgress(micVerified: micVerified, speakerConfirmed: m.speakerHeard,
                                              micRequired: m.config.selectedCapabilities.contains(.voice)).complete
                if done { StatusPill(text: "Sound check complete", tone: .ok) }
            }
            StageRow(symbol: "mic", title: micVerified ? "I can hear you" : "Say something",
                     detail: micDetail, emphasized: micVerified) {
                HStack(spacing: 10) {
                    MicOrb(levels: m.levels, active: m.micTesting, verified: micVerified)
                    if !micVerified || m.micTesting {
                        Button(m.micTesting ? "Stop" : (m.micTestPermissionRequesting ? "Waiting…" : "Start")) { m.toggleMicTest() }
                            .buttonStyle(PearlButton(prominent: !m.micTesting))
                            .disabled(m.micTestPermissionRequesting || (!m.micTesting && m.permissions.microphone == .denied))
                    } else {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(T.ok).accessibilityLabel("Microphone verified")
                    }
                }
            }
            if m.permissions.microphone == .denied {
                Button("Microphone is off. Open System Settings") { m.permissions.openSettings("Privacy_Microphone") }
                    .buttonStyle(.plain).font(T.caption).foregroundStyle(T.amber)
            }
            StageRow(symbol: "speaker.wave.2", title: m.speakerHeard ? "Speaker confirmed" : "Listen for a tone",
                     detail: speakerDetail, emphasized: m.speakerHeard) {
                HStack(spacing: 8) {
                    LiveLevelBar(levels: m.levels, source: \.play).frame(width: 46)
                    if m.speakerHeard {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(T.ok).accessibilityLabel("Speaker confirmed")
                    } else if speakerNote?.hasPrefix("Tone played") == true && !m.speakerTesting {
                        Button("Heard it") { m.confirmSpeakerHeard(true); speakerNote = nil }.buttonStyle(PearlButton(prominent: true))
                        Button("No") { m.confirmSpeakerHeard(false); speakerNote = "Pick another speaker below, then play it again." }.buttonStyle(PearlButton())
                    } else {
                        Button(m.speakerTesting ? "Playing…" : "Play") { Task { speakerNote = await m.playSpeakerTest() } }
                            .buttonStyle(PearlButton()).disabled(m.speakerTesting)
                    }
                }
            }
        }
    }
    var micDetail: String {
        if micVerified { return "Verified on this Mac. Nothing was recorded or sent." }
        if let f = m.setupFailures[.microphone] { return f }
        if m.micTesting { return m.micLevel > m.voice.gateLevel ? "Hearing you. Keep going for a second…" : "Listening locally. Speak a short sentence." }
        return "A quick local test. Audio stays on this Mac."
    }
    var speakerDetail: String {
        if m.speakerHeard { return "You heard the test tone." }
        if let n = speakerNote { return n.hasPrefix("Tone played") ? "Did you hear the tone?" : n }
        return "Plays a short tone through your selected speaker."
    }
}

/// Mic orb driven only by the real input level; static when idle.
struct MicOrb: View {
    @ObservedObject var levels: AudioLevels
    let active: Bool
    let verified: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let l = active ? CGFloat(min(1, sqrt(Double(levels.mic)) * 2.2)) : 0
        ZStack {
            Circle().fill((verified ? T.ok : T.pearl).opacity(0.10 + 0.25 * l)).scaleEffect(reduceMotion ? 1 : 1 + 0.45 * l)
            Circle().fill(verified ? T.ok : T.pearl).frame(width: 8, height: 8).opacity(active || verified ? 1 : 0.35)
        }
        .frame(width: 26, height: 26)
        .animation(reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.7), value: l)
        .accessibilityHidden(true)
    }
}

// MARK: One-step Gemini connection

/// Opens the Gemini key page, then watches the clipboard while the app is in the
/// foreground and offers the copied key in one tap. The key is saved to Keychain and
/// marked ready only after a real request answers.
struct QuickGeminiConnect: View {
    @EnvironmentObject var m: AppModel
    @State private var copiedKey: String?
    @State private var lastChange = NSPasteboard.general.changeCount
    @State private var status = ""
    @State private var busy = false
    @State private var waitingForCopy = false
    @State private var manual = false

    var connected: Bool { m.verified["key.gemini"] == "ok" }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if connected {
                StageRow(symbol: "checkmark.seal", title: "Gemini is connected", detail: "Your key answered a real request and is stored in your Keychain.", emphasized: true) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(T.ok).accessibilityLabel("Connected")
                }
            } else if let key = copiedKey {
                StageRow(symbol: "doc.on.clipboard", title: "Use the key you just copied?", detail: "Ending in …\(key.suffix(4)). It goes straight to your Keychain.", emphasized: true) {
                    HStack(spacing: 8) {
                        Button(busy ? "Connecting…" : "Connect") { connect(key) }.buttonStyle(PearlButton(prominent: true)).disabled(busy)
                            .keyboardShortcut(.return, modifiers: .command)
                        Button("Not this") { copiedKey = nil }.buttonStyle(PearlButton()).disabled(busy)
                    }
                }
            } else {
                StageRow(symbol: "key", title: waitingForCopy ? "Copy your key in the browser" : "Get a free Gemini key",
                         detail: waitingForCopy ? "Click “Create API key”, then copy it. \(m.assistantName) will pick it up when you come back." : "Opens Google AI Studio. Sign in, create a key, copy it.") {
                    Button(waitingForCopy ? "Open again" : "Open AI Studio") {
                        NSWorkspace.shared.open(URL(string: "https://aistudio.google.com/apikey")!)
                        lastChange = NSPasteboard.general.changeCount
                        waitingForCopy = true
                    }.buttonStyle(PearlButton(prominent: !waitingForCopy))
                }
            }
            if !status.isEmpty {
                Text(status).font(T.caption).foregroundStyle(status.hasPrefix("Connected") ? T.ok : T.danger).fixedSize(horizontal: false, vertical: true)
            }
            if !connected {
                Button(manual ? "Hide manual entry" : "I already have a key") { withAnimation(T.spring) { manual.toggle() } }
                    .buttonStyle(.plain).font(T.caption).foregroundStyle(T.muted)
                if manual {
                    GlassCard { CredentialField(title: "Gemini API key", account: "gemini", placeholder: "AIza…", helpURL: "https://aistudio.google.com/apikey") }
                        .transition(.opacity)
                }
            }
            // Optional: OpenAI as a planning fallback. Skippable; validated by a real authenticated
            // models-list request (no generation, no charge) before it is stored in the Keychain.
            DisclosureGroup("Optional: add an OpenAI key as a backup planner") {
                CredentialField(title: "OpenAI API key", account: "openai", placeholder: "sk-…", helpURL: "https://platform.openai.com/api-keys")
                Text("Skip this if you don't use OpenAI. Thozha marks it ready only after OpenAI accepts the key.")
                    .font(T.caption).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true)
            }
            .font(T.caption).foregroundStyle(T.muted)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in inspectClipboard() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in if waitingForCopy && NSApp.isActive { inspectClipboard() } }
    }

    /// Only reads the clipboard after the user opened the key page, and only offers it
    /// when it has the shape of a Gemini key. The value is never logged or displayed.
    func inspectClipboard() {
        guard waitingForCopy, !connected, copiedKey == nil else { return }
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChange else { return }
        lastChange = pb.changeCount
        if let s = pb.string(forType: .string), ProviderKeyShape.looksLikeGeminiKey(s) {
            withAnimation(T.spring) { copiedKey = s.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }

    func connect(_ key: String) {
        busy = true; status = ""
        Task {
            if let e = await m.saveKey(key, account: "gemini") { status = e }
            else {
                copiedKey = nil; waitingForCopy = false
                // Clear the copied secret from the clipboard once it's safely stored.
                if NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) == key { NSPasteboard.general.clearContents() }
                status = m.verified["key.gemini"] == "ok" ? "Connected and answering." : "Saved. Confirm your tier below to run one short test."
            }
            busy = false
        }
    }
}

// MARK: Activation greeting status

struct GreetingStatus: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        if let c = m.greetingChannel {
            HStack(spacing: 8) {
                Image(systemName: c == .silent ? "speaker.slash" : "waveform").foregroundStyle(T.muted)
                Text(text(c)).font(T.caption).foregroundStyle(T.muted)
            }.accessibilityElement(children: .combine)
        }
    }
    func text(_ c: GreetingChannel) -> String {
        switch c {
        case .geminiLive: "\(m.assistantName) is greeting you with its Live voice."
        case .onDevice: "Greeting spoken with this Mac's built-in voice."
        case .silent: "Voice is off, so \(m.assistantName) will greet you in text."
        }
    }
}

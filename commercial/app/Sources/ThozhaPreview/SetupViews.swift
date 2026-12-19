import SwiftUI
import AppKit
import ThozhaCore
import ThozhaAX

// MARK: - Shared components

/// Secure credential entry: ⌘V and context-menu paste (via the app Edit menu
/// and the standard field editor), show/hide, explicit Paste button, real
/// validation, replace and delete. The value never leaves this view except to
/// the validator and the Keychain.
struct CredentialField: View {
    @EnvironmentObject var m: AppModel
    let title: String
    let account: String
    let placeholder: String
    let helpURL: String
    @State private var value = ""
    @State private var reveal = false
    @State private var status = ""
    @State private var checking = false
    @FocusState private var focused: Bool

    var configured: Bool { _ = m.revision; return m.credentialIsPresent(account) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(T.headline)
                Spacer()
                StatusPill(text: configured ? (m.verified["key.\(account)"] == "ok" ? "Verified" : "Saved")
                           : (m.keyAccessDenied(account) ? "Access needed" : (m.credentialCheckPending(account) ? "Checking…" : "Not set")),
                           tone: configured ? .ok : (m.keyAccessDenied(account) ? .warn : .muted))
            }
            HStack(spacing: 8) {
                Group {
                    if reveal { TextField(configured ? "Paste a new key to replace" : placeholder, text: $value) }
                    else { SecureField(configured ? "Paste a new key to replace" : placeholder, text: $value) }
                }
                .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                .focused($focused).onSubmit(save)
                .accessibilityLabel("\(title) key")
                Button { reveal.toggle() } label: { Image(systemName: reveal ? "eye.slash" : "eye") }
                    .buttonStyle(.plain).foregroundStyle(T.muted).help(reveal ? "Hide" : "Show")
                    .accessibilityLabel(reveal ? "Hide key" : "Show key")
                Button("Paste") {
                    if let s = NSPasteboard.general.string(forType: .string) { value = s.trimmingCharacters(in: .whitespacesAndNewlines); focused = true }
                }.buttonStyle(.plain).font(T.label).foregroundStyle(T.muted)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(T.graphite2.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused ? T.pearl.opacity(0.45) : T.hairline))
            HStack(spacing: 10) {
                Button(checking ? "Checking…" : (configured ? "Replace" : "Connect"), action: save)
                    .buttonStyle(PearlButton(prominent: true)).disabled(checking || value.isEmpty)
                if configured {
                    Button(checking ? "Checking…" : "Verify saved key") {
                        checking = true
                        status = ""
                        Task {
                            status = await m.validateStoredKey(account) ?? "Provider key validated; no model generation was sent."
                            checking = false
                        }
                    }.buttonStyle(PearlButton()).disabled(checking)
                }
                if configured { Button("Remove") { m.deleteKey(account); status = "Removed from \(m.credentialStoreName)." }.buttonStyle(PearlButton()) }
                if m.keyAccessDenied(account) {
                    Button(m.authorizingKey == account ? "Waiting for macOS…" : "Allow Keychain access") {
                        Task {
                            status = await m.authorizeKey(account)
                                ? "Connected — existing Keychain entry available."
                                : "Keychain access was not granted. Your existing entry was not changed."
                        }
                    }.buttonStyle(PearlButton()).disabled(m.authorizingKey != nil || checking)
                }
                Link("Get a key ↗", destination: URL(string: helpURL)!).font(T.caption).foregroundStyle(T.muted)
                Spacer()
            }
            if !status.isEmpty { Text(status).font(T.caption).foregroundStyle(status.hasPrefix("Connected") || status.hasPrefix("Removed") ? T.ok : T.danger) }
        }
    }

    func save() {
        let v = value; guard !v.isEmpty else { return }
        checking = true; status = ""
        Task {
            if let e = await m.saveKey(v, account: account) { status = e }
            else { status = m.usingDevelopmentCredentials ? "Connected — stored in the development credential file (unencrypted)." : "Connected — stored in your Keychain."; value = ""; reveal = false }
            checking = false
        }
    }
}

struct StatusPill: View {
    enum Tone { case ok, muted, warn, bad }
    let text: String; let tone: Tone
    var body: some View {
        let c: Color = switch tone { case .ok: T.ok; case .muted: T.muted; case .warn: T.amber; case .bad: T.danger }
        HStack(spacing: 5) { Circle().fill(c).frame(width: 6, height: 6); Text(text) }
            .font(T.footnoteStrong).foregroundStyle(c)
            .padding(.horizontal, 8).padding(.vertical, 3).background(c.opacity(0.10), in: Capsule())
    }
}

struct GlassCard<Content: View>: View {
    var selected = false
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: [T.graphite2.opacity(0.85), T.graphite.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? T.pearl.opacity(0.55) : T.hairline, lineWidth: selected ? 1.2 : 1))
    }
}

// MARK: - Voice picker (shared by setup and settings)

struct VoicePicker: View {
    @EnvironmentObject var m: AppModel
    @State var feminine = false
    var body: some View {
        let cfg = m.config
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $feminine) { Text("Masculine").tag(false); Text("Feminine").tag(true) }
                .pickerStyle(.segmented).frame(width: 240).labelsHidden()
            Text("Voices are Google's Gemini Live prebuilt voices. Gender grouping is a listening description; preview to choose.")
                .font(T.caption).foregroundStyle(T.muted)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 8)], spacing: 8) {
                ForEach(VoiceCatalog.all.filter { $0.feminine == feminine }) { v in
                    Button { m.configure { $0.voice = v.id } } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(v.id).font(T.calloutStrong)
                                Text(v.character).font(T.footnote).foregroundStyle(T.muted)
                            }
                            Spacer(minLength: 0)
                            Button { m.previewing == v.id ? m.stopPreview() : m.preview(voice: v.id) } label: {
                                Image(systemName: m.previewing == v.id ? "stop.fill" : "play.fill").font(T.footnote)
                                    .frame(width: 22, height: 22).background(T.graphite2, in: Circle())
                            }.buttonStyle(.plain).disabled(!m.geminiInferenceAllowed)
                                .help(m.geminiInferenceAllowed ? "Hear \(v.id)" : "Verify the configured Gemini key and confirm the Free-tier project before a request")
                                .accessibilityLabel("Preview \(v.id)")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .background(cfg.voice == v.id ? T.pearl.opacity(0.10) : T.graphite.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(cfg.voice == v.id ? T.pearl.opacity(0.6) : T.hairline))
                    }.buttonStyle(.plain)
                }
            }
            HStack(spacing: 18) {
                Picker("Style", selection: Binding(get: { cfg.style }, set: { v in m.configure { $0.style = v } })) {
                    ForEach(SpeakingStyle.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.frame(width: 210)
                Picker("Language", selection: Binding(get: { cfg.language }, set: { v in m.configure { $0.language = v } })) {
                    ForEach(SpeechLanguage.allCases, id: \.self) { Text($0.label).tag($0) }
                }.frame(width: 220)
            }
            if !m.hasGeminiKey { Text("Previews play real Gemini Live audio once your Gemini key is connected.").font(T.caption).foregroundStyle(T.amber) }
            else if m.verified["voice.preview"] == "ok" { Text("Preview audio received from Gemini Live.").font(T.caption).foregroundStyle(T.ok) }
            if !m.voiceStatus.isEmpty, m.voiceStatus.hasPrefix("Preview failed") { Text(m.voiceStatus).font(T.caption).foregroundStyle(T.danger) }
        }.onAppear { feminine = VoiceCatalog.all.first { $0.id == cfg.voice }?.feminine ?? false }
    }
}

struct AudioPanel: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let cfg = m.config
        let ins = AudioDevices.list(input: true), outs = AudioDevices.list(input: false)
        VStack(alignment: .leading, spacing: 10) {
            Picker("Microphone", selection: Binding(get: { cfg.inputDeviceUID ?? "" }, set: { v in m.configure { $0.inputDeviceUID = v.isEmpty ? nil : v } })) {
                Text("System default").tag(""); ForEach(ins) { Text($0.name).tag($0.uid) }
            }
            Picker("Speaker", selection: Binding(get: { cfg.outputDeviceUID ?? "" }, set: { v in m.configure { $0.outputDeviceUID = v.isEmpty ? nil : v } })) {
                Text("System default").tag(""); ForEach(outs) { Text($0.name).tag($0.uid) }
            }
            HStack {
                Text("Sensitivity").frame(width: 90, alignment: .leading)
                Slider(value: Binding(get: { cfg.micSensitivity }, set: { v in m.configure { $0.micSensitivity = v }; m.voice.sensitivity = v }), in: 0...1)
                Text(cfg.micSensitivity > 0.66 ? "Quiet speech" : cfg.micSensitivity < 0.33 ? "Noisy room" : "Balanced").font(T.caption).foregroundStyle(T.muted).frame(width: 80)
            }
            HStack(spacing: 12) {
                Button(m.micTesting ? "Stop test" : (m.micTestPermissionRequesting ? "Waiting for permission…" : "Test microphone")) {
                    m.toggleMicTest()
                }.buttonStyle(PearlButton(prominent: !m.micTesting)).disabled(m.micTestPermissionRequesting || (!m.micTesting && m.permissions.microphone == .denied))
                Text("Mic").font(T.caption).foregroundStyle(T.muted); LiveLevelBar(levels: m.levels, source: \.mic)
                Text("Speaker").font(T.caption).foregroundStyle(T.muted); LiveLevelBar(levels: m.levels, source: \.play)
                if m.micTesting { Text(m.micLevel > m.voice.gateLevel ? "Hearing you" : "Below threshold").font(T.caption).foregroundStyle(m.micLevel > m.voice.gateLevel ? T.ok : T.muted) }
            }
            if let feedback = m.micTestFeedback {
                Text(feedback).font(T.caption).foregroundStyle(m.setupFailures[.microphone] == nil ? T.muted : T.danger)
            } else if m.permissions.microphone == .denied {
                Text("macOS reports microphone access denied for this Preview build.").font(T.caption).foregroundStyle(T.danger)
            }
            if m.permissions.microphone == .denied {
                Button("Open System Settings") { m.permissions.openSettings("Privacy_Microphone") }
                    .buttonStyle(.plain).font(T.caption).foregroundStyle(T.amber)
            }
            Picker("Listening", selection: Binding(get: { cfg.listeningMode ?? .continuous }, set: { m.setListeningMode($0) })) {
                Text("Continuous (addressed speech)").tag(ListeningMode.continuous)
                Text("Wake word (“\(m.assistantName)”)").tag(ListeningMode.wakeWord)
                Text("Push-to-talk (⌘⇧Space)").tag(ListeningMode.pushToTalk)
            }
            Toggle("Compatible Gemini model fallback (same quota)", isOn: Binding(get: { cfg.allowGeminiModelFallback ?? true }, set: { v in m.configure { $0.allowGeminiModelFallback = v } }))
            Text("The microphone test stops an active voice session and stays on this Mac — no audio is sent. Echo cancellation uses macOS voice processing; say “stay quiet” or “stop listening” anytime to pause.")
                .font(T.caption).foregroundStyle(T.muted)
        }
    }
}

/// A user assertion for quota gating; this never reads billing details or
/// performs inference. Setup separately requires an explicit test action.
struct GeminiFreeTierConfirmation: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("I confirmed this project is on the Free tier in Google AI Studio",
                   isOn: Binding(get: { m.config.geminiFreeTierConfirmed == true },
                                 set: { m.setGeminiFreeTierConfirmed($0) }))
            Text("This is your confirmation, not a live quota measurement. Thozha sends no inference request until you run a test; an exhausted free quota should fail with a rate-limit error, without paid fallback.")
                .font(T.caption).foregroundStyle(T.muted)
            Link("View AI Studio rate limits", destination: URL(string: "https://aistudio.google.com/rate-limit?timeRange=last-28-days")!)
                .font(T.caption)
        }
    }
}

// MARK: - Reasoning selection (shared)

struct ReasoningCards: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let cfg = m.config
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ForEach(ReasoningVendor.allCases, id: \.self) { vendor in
                    let isPrimary = cfg.primary?.vendor == vendor
                    let isSecondary = cfg.secondary?.vendor == vendor
                    GlassCard(selected: isPrimary) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(vendor == .claude ? "CLAUDE" : "OPENAI").font(.system(size: 15, weight: .bold)).tracking(2)
                                Spacer()
                                if isPrimary { StatusPill(text: "Coding engine", tone: .ok) }
                                else if isSecondary { StatusPill(text: cfg.secondary?.method == .api ? "Gemini fallback" : "Selected CLI", tone: .warn) }
                            }
                            Text(vendor == .claude ? "Anthropic's Claude models" : "OpenAI's GPT models").font(T.caption).foregroundStyle(T.muted)
                            ForEach(AuthMethod.allCases, id: \.self) { method in
                                let choice = ReasoningChoice(vendor: vendor, method: method)
                                let current = cfg.primary == choice || cfg.secondary == choice
                                Button {
                                    m.configure { s in
                                        if s.primary == nil || s.primary?.vendor == vendor { s.primary = choice; if s.secondary?.vendor == vendor { s.secondary = nil } }
                                        else { s.secondary = choice }
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: current ? "largecircle.fill.circle" : "circle").foregroundStyle(current ? T.pearl : T.muted)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(choice.label).font(.system(size: 12.5, weight: .medium))
                                            Text(method == .api ? "Pay-as-you-go API key · works in every edition"
                                                 : (AppModel.cliAllowed ? "Your own CLI sign-in · personal use only" : "Not available in commercial builds"))
                                                .font(T.footnote).foregroundStyle(method == .cli ? T.amber : T.muted)
                                        }
                                        Spacer()
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(method == .cli && !AppModel.cliAllowed)
                            }
                        }
                    }
                }
            }
            FastPlannerPanel()
            HStack {
                if cfg.secondary != nil {
                    Toggle(cfg.secondary?.method == .api
                           ? "Use secondary API if Gemini or the coding engine fails"
                           : "Use secondary CLI only if the coding engine fails",
                           isOn: Binding(get: { cfg.allowFallback }, set: { v in m.configure { $0.allowFallback = v } }))
                    Button("Remove secondary") { m.configure { $0.secondary = nil; $0.allowFallback = false } }.buttonStyle(.link)
                } else {
                    Text("Choose a selected engine for coding and an optional API fallback for Gemini. General chat and computer work use Gemini.").font(T.caption).foregroundStyle(T.muted)
                }
            }
            Text("CLI sign-ins (Codex, Claude Code) use your personal subscription through the tool's own login. Thozha never reads their credential files. They're for personal use only and are excluded from the commercial product, which uses API keys.")
                .font(T.caption).foregroundStyle(T.muted)
        }
    }
}

struct ReasoningAuthPanel: View {
    @EnvironmentObject var m: AppModel
    let choice: ReasoningChoice
    let role: String
    @State var cli: CLIStatus?
    @State var testStatus = ""
    @State var testing = false
    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack { Text("\(role): \(choice.label)").font(T.headlineLarge); Spacer()
                    let tag = choice.method == .cli ? "cli.\(choice.vendor.rawValue)" : "infer.\(choice.keyAccount)"
                    StatusPill(text: m.verified[tag] == "ok" ? "Answered in \(m.verified["\(tag).ms"] ?? "?") ms" : "Not tested", tone: m.verified[tag] == "ok" ? .ok : .muted) }
                if choice.method == .api {
                    CredentialField(title: choice.vendor == .openai ? "OpenAI API key" : "Anthropic API key",
                                    account: choice.keyAccount, placeholder: choice.vendor == .openai ? "sk-…" : "sk-ant-…",
                                    helpURL: choice.vendor == .openai ? "https://platform.openai.com/api-keys" : "https://console.anthropic.com/settings/keys")
                } else {
                    let tool: CLITool = choice.vendor == .openai ? .codex : .claude
                    if let c = cli {
                        Text(c.path == nil ? c.detail : "\(c.version ?? tool.rawValue) · \(c.detail)").font(T.caption)
                            .foregroundStyle(c.signedIn == true ? T.ok : (c.path == nil ? T.danger : T.muted))
                    } else { Text("Checking for \(tool.rawValue)…").font(T.caption).foregroundStyle(T.muted) }
                    HStack {
                        Button("Re-check") { Task { cli = await CLIRunner.status(tool) } }.buttonStyle(PearlButton())
                        if cli?.path != nil {
                            Button("Sign in…") { openTerminal(tool, tool == .codex ? "login" : "") }.buttonStyle(PearlButton())
                            Button("Sign out…") { openTerminal(tool, tool == .codex ? "logout" : "/logout") }.buttonStyle(PearlButton())
                        }
                    }
                    Text("Sign-in opens the CLI's own login in Terminal. Return here and run the test.").font(T.caption).foregroundStyle(T.muted)
                }
                HStack {
                    Button(testing ? "Testing…" : "Run a real test request") {
                        testing = true; testStatus = ""
                        Task {
                            let failure = await m.testReasoning(choice)
                            testStatus = failure ?? "Provider connection verified."
                            testing = false
                        }
                    }.buttonStyle(PearlButton(prominent: true)).disabled(testing)
                    if !testStatus.isEmpty { Text(testStatus).font(T.caption).foregroundStyle(testStatus == "Provider connection verified." ? T.ok : T.danger) }
                }
            }
        }
        .onAppear { refreshCLI() }
        .onChange(of: choice) { _, _ in refreshCLI() }
    }

    func refreshCLI() {
        let c = choice
        guard c.method == .cli else { return }
        Task { @MainActor in cli = await CLIRunner.status(c.vendor == .openai ? .codex : .claude) }
    }

    func openTerminal(_ tool: CLITool, _ arg: String) {
        guard let path = CLIRunner.locate(tool) else { return }
        let cmd = arg.isEmpty ? path : "\(path) \(arg)"
        let script = "tell application \"Terminal\" to do script \"\(cmd.replacingOccurrences(of: "\"", with: "\\\""))\"\nactivate application \"Terminal\""
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if err != nil { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(cmd, forType: .string)
            testStatus = "Couldn't open Terminal; the command was copied — paste it into Terminal." }
    }
}

// MARK: - Permissions (shared)

struct PermissionsPanel: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var p: Permissions
    var body: some View {
        VStack(spacing: 8) {
            row("Accessibility", "Read control names and operate apps when you ask. Required for “do it for me” and the Pointer.", p.accessibility,
                request: { p.requestAccessibility(); p.openSettings("Privacy_Accessibility") })
            row("Microphone", "Hear you while voice is on. Never listens in the background.", p.microphone, request: p.requestMicrophone)
            row("Automation", "Control your browser and Finder by name when you ask (tabs, navigation).", p.automation, request: p.requestAutomation)
            row("Notifications", "Tell you when background work finishes.", p.notifications, request: p.requestNotifications)
            row("Screen Recording (optional)", "Only for “explain this” on content Accessibility can't read. Thozha works without it.", p.screenRecording,
                request: { p.requestScreenRecording(); p.openSettings("Privacy_ScreenCapture") })
        }.onAppear { p.refresh() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in p.refresh() }
    }
    func row(_ t: String, _ why: String, _ s: Permissions.State, request: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(t).font(T.headline)
                Text(why).font(T.caption).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if s == .granted { StatusPill(text: "Granted", tone: .ok) }
            else {
                StatusPill(text: s == .denied ? "Off" : (s == .unknown ? "Unknown" : "Not requested"), tone: .muted)
                Button(s == .denied ? "Open Settings" : "Allow") { request() }.buttonStyle(PearlButton(prominent: true))
            }
        }.padding(12).background(T.graphite.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - Guided setup

struct Onboarding: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var stage: SetupStage { m.config.stage }
    /// Brand intro plays only on a true first launch (welcome, never resumed mid-setup).
    @State private var showIntro = true
    @State private var introReveal = 1.0

    var coreState: CoreState {
        let caps = [m.permissions.accessibility, m.permissions.microphone, m.permissions.automation, m.permissions.notifications]
            .filter { $0 == .granted }.count
        let connected = (m.verified["key.gemini"] == "ok" || m.verified["voice.preview"] == "ok" ? 1 : 0) + (m.reasoningReady ? 1 : 0)
        let required = m.setupResults.filter { m.config.selectedCapabilities.contains($0.capability) && !$0.capability.isOptional }
        let verified = required.filter { $0.state == .verified }.count
        let progress = required.isEmpty ? (m.setupCanFinish ? 1 : 0) : Double(verified) / Double(required.count)
        let environment = m.setupEnvironment
        return CoreState(stage: stage.rawValue, level: min(1, sqrt(Double(max(m.micLevel, m.playLevel))) * 2.2),
                         connected: connected, capabilities: caps, error: false, reduceMotion: reduceMotion,
                         setupProgress: progress, reveal: introReveal,
                         hardwareReady: environment.hasInputDevice || environment.hasOutputDevice)
    }

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                // One continuous scene: the entity persists across every stage and is
                // transformed by it (camera, form, material) instead of being replaced.
                IntelligenceCoreView(state: coreState)
                    .frame(width: g.size.width * 0.62, height: g.size.height)
                    .offset(x: stage == .welcome || stage == .done ? g.size.width * 0.02 : -g.size.width * 0.06)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center) {
                        Text(m.assistantName.uppercased()).font(T.label).tracking(6).foregroundStyle(T.pearl.opacity(0.8))
                        Spacer()
                        StageRail(current: stage)
                    }.padding(.horizontal, 36).padding(.top, 26)
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 0) {
                        // Hug short content; scroll only when a stage exceeds the window.
                        ViewThatFits(in: .vertical) {
                            stageBody
                            ScrollView { stageBody }.scrollIndicators(.never)
                        }
                        navigation.padding(.top, 10)
                    }
                    .padding(28)
                    .frame(width: stage == .welcome || stage == .done ? min(520, g.size.width * 0.44) : min(600, g.size.width * 0.52))
                    .background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(
                        LinearGradient(colors: [T.pearl.opacity(0.16), T.pearl.opacity(0.03)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .frame(maxHeight: g.size.height - 140)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 36)
                    .padding(.top, 74)
                    .frame(maxHeight: .infinity, alignment: .center)
                }
            }
        }
        .overlay { if showIntro { BrandIntro(name: m.assistantName, reveal: $introReveal) { withAnimation(.easeOut(duration: 0.6)) { showIntro = false } }.transition(.opacity) } }
        .animation(reduceMotion ? nil : T.pane, value: stage)   // velocity-preserving: Back/Continue mid-transition re-targets smoothly
        .onAppear {
            m.permissions.refresh(); FrameStats.shared.reset()
            if stage != .welcome || reduceMotion { showIntro = false }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in m.dumpFrameStats() }
    }

    func go(_ s: SetupStage) { m.stopPreview(); if m.micTesting { m.toggleMicTest() }; m.configure { $0.stage = s } }

    var stageBody: some View {
        VStack(alignment: .leading, spacing: 18) { content }
            .padding(.top, 8).padding(.bottom, 16)
            .id(stage)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.985, anchor: .top)),
                removal: .opacity.combined(with: .offset(y: -10))))
    }

    @ViewBuilder var navigation: some View {
        HStack {
            if stage != .welcome { Button("Back") { withAnimation(reduceMotion ? nil : T.pane) { go(previousStage) } }.buttonStyle(PearlButton()).keyboardShortcut(.leftArrow, modifiers: .command) }
            Spacer()
            if let skip = skipLabel { Button(skip) { advance(skipping: true) }.buttonStyle(.plain).foregroundStyle(T.muted).font(T.caption) }
            Button(stage == .done ? "Open \(m.assistantName)" : (stage == .welcome ? "Begin" : "Continue")) { advance(skipping: false) }
                .buttonStyle(PearlButton(prominent: true)).keyboardShortcut(.defaultAction).disabled(!canContinue)
        }
    }

    var skipLabel: String? {
        if stage == .conversation && !(m.verified["key.gemini"] == "ok" && m.config.geminiFreeTierConfirmed == true) {
            return "Set up Gemini later"
        }
        return SetupNavigation.skipLabel(stage: stage, hasGeminiKey: m.hasGeminiKey,
                                         hasPrimary: m.config.primary != nil, reasoningReady: m.reasoningReady)
    }
    var canContinue: Bool {
        switch stage {
        case .personalize: !m.config.assistantName.trimmingCharacters(in: .whitespaces).isEmpty
        case .conversation: m.config.conversationSkipped || (m.verified["key.gemini"] == "ok" && m.config.geminiFreeTierConfirmed == true)
        // Navigation only; readiness itself is decided by the live checks at `.checks`.
        // Skipping cloud conversation must not trap the user on the reasoning stage (offline setup).
        case .reasoning: m.hasGeminiKey || m.config.conversationSkipped
        case .authentication: m.reasoningReady || m.hasGeminiKey || m.config.conversationSkipped
        case .checks, .done: m.setupCanFinish
        default: true
        }
    }
    func advance(skipping: Bool) {
        if stage == .conversation {
            m.configure {
                $0.conversationSkipped = skipping
                var selected = $0.selectedCapabilities
                if skipping {
                    selected.remove(.conversation)
                    selected.remove(.voice)
                } else {
                    selected.insert(.conversation)
                }
                $0.enabledCapabilities = selected
            }
        }
        if stage == .done { m.finishOnboarding(); return }
        // Low-friction: skip stages already satisfied by real, detected state (verified
        // Gemini, signed-in reasoning, granted permissions) and keep optional demos out of the way.
        // `.checks` is never skipped, so readiness is always re-verified before finishing.
        let satisfied = SetupScan.satisfied(m.setupEnvironment, capabilities: m.config.selectedCapabilities)
        let next = SetupScan.next(after: stage, skipping: skipping, satisfied: satisfied) { s in
            SetupScan.notApplicable(mode: m.operatingMode).contains(s)
                || s == .pointer || (s == .authentication && m.config.primary == nil)
                || (s == .voice && m.config.conversationSkipped == true)
        }
        withAnimation(reduceMotion ? nil : T.pane) { go(next) }
    }

    /// Back skips stages that don't apply (offline cloud sign-in, hidden demos).
    var previousStage: SetupStage {
        var p = SetupStage(rawValue: max(0, stage.rawValue - 1)) ?? .welcome
        let na = SetupScan.notApplicable(mode: m.operatingMode)
        while p != .welcome && (na.contains(p) || p == .pointer || (p == .authentication && m.config.primary == nil)) {
            p = SetupStage(rawValue: p.rawValue - 1) ?? .welcome
        }
        return p
    }

    @ViewBuilder var content: some View {
        switch stage {
        case .welcome:
            Heading(kicker: "WELCOME", title: "Meet \(m.assistantName).", sub: "Your personal intelligence for the Mac. It talks with you, works in your apps, and learns how you work. Anything already set up is skipped, and your progress is saved as you go.")
            SetupScanPanel()
            ModeCards()
            VStack(alignment: .leading, spacing: 10) {
                Bullet("waveform", "Natural voice conversation, in English, Tamil or Tanglish")
                Bullet("cursorarrow.motionlines", "Operates apps you choose, and shows you how with the Pointer")
                Bullet("lock.shield", "Your keys stay in your Keychain. No analytics. No screen recording by default.")
            }
        case .personalize:
            Heading(kicker: "PERSONALIZE", title: "Make it yours.", sub: "What should your assistant be called, and what should it call you?")
            LabeledInput(label: "Assistant name", text: Binding(get: { m.config.assistantName }, set: { v in m.configure { $0.assistantName = v } }), prompt: "Thozha")
            LabeledInput(label: "Your name (optional)", text: Binding(get: { m.config.userName }, set: { v in m.configure { $0.userName = v } }), prompt: "e.g. Vijay")
            Text("You can say “change your name to …” any time.").font(T.caption).foregroundStyle(T.muted)
        case .voice:
            Heading(kicker: "VOICE", title: "How should \(m.assistantName) sound?", sub: "Pick a voice, then a ten-second sound check so \(m.assistantName) can hear you and you can hear it.")
            VoicePicker()
            AudioCheckCard()
            DisclosureGroup("Devices, sensitivity and listening") { AudioPanel().padding(.top, 6) }
                .font(T.caption).foregroundStyle(T.muted).tint(T.muted)
            DisclosureGroup("Island glow") { VStack(alignment: .leading, spacing: 8) {
                Text("ISLAND GLOW").font(T.footnoteStrong).foregroundStyle(T.muted)
                Picker("Colour", selection: $m.glowHue) { Text("Pearl").tag("pearl"); Text("Amber").tag("amber"); Text("Violet").tag("violet") }
                    .pickerStyle(.segmented)
                Slider(value: $m.glowIntensity, in: 0...1) { Text("Intensity") }
                Slider(value: $m.glowSpread, in: 2...24) { Text("Spread") }
                Slider(value: $m.glowSoftness, in: 0...1) { Text("Softness") }
                Text("Driven only by real microphone and playback level; fades fully in silence.").font(T.caption).foregroundStyle(T.muted)
            }.padding(.top, 6) }.font(T.caption).foregroundStyle(T.muted).tint(T.muted)
        case .conversation:
            Heading(kicker: "CONVERSATION ENGINE", title: "Connect Gemini.", sub: "Gemini powers conversation and Live voice. It's free to start and takes about thirty seconds.")
            QuickGeminiConnect()
            if m.hasGeminiKey { GeminiFreeTierConfirmation() }
            Picker("Live model", selection: Binding(get: { m.config.liveModel }, set: { v in m.configure { $0.liveModel = v } })) {
                Text("Gemini 4 Live (current)").tag("models/gemini-4-live")
                Text("Gemini 3.8 Live").tag("models/gemini-3.8-live")
                Text("Gemini 3.1 Flash Live (preview)").tag("models/gemini-3.1-flash-live-preview")
                Text("Gemini 2.5 Flash native audio").tag("models/gemini-2.5-flash-native-audio-preview-09-2025")
            }.frame(maxWidth: 420)
            if m.hasGeminiKey {
                HStack { Button(m.previewing != nil ? "Playing…" : "Play a live test") { m.preview(voice: m.config.voice) }.buttonStyle(PearlButton(prominent: true)).disabled(m.previewing != nil)
                    LiveLevelBar(levels: m.levels, source: \.play)
                    if m.verified["voice.preview"] == "ok" { StatusPill(text: "Live audio received", tone: .ok) } }
            }
            Text("Free-tier keys have small per-minute quotas. If you see “rate-limited”, wait a minute or enable billing in Google AI Studio.").font(T.caption).foregroundStyle(T.muted)
        case .reasoning:
            Heading(kicker: "REASONING ENGINE", title: "Choose who does the heavy thinking.", sub: "Complex tasks, background agents and computer control use this engine. Everyday conversation stays on Gemini Live.")
            ReasoningCards()
            LocalModelSetupView()
        case .authentication:
            Heading(kicker: "SIGN IN", title: "Connect your reasoning engine.", sub: "Each connection is checked with a real, minimal request. Nothing is marked ready until it answers.")
            if let p = m.config.primary { ReasoningAuthPanel(choice: p, role: "Coding engine") }
            if let s = m.config.secondary { ReasoningAuthPanel(choice: s, role: "Fallback") }
        case .permissions:
            Heading(kicker: "PERMISSIONS", title: "Let \(m.assistantName) help.", sub: "Only what your chosen features need is required. Anything you've already allowed stays allowed.")
            OnboardingPermissions(p: m.permissions)
        case .pointer:
            Heading(kicker: "THOZHA POINTER", title: "See it point — for real.", sub: "Opens a fresh TextEdit document (a harmless scratch file), finds a real control by Accessibility, and points at it. Nothing is clicked.")
            PointerDemo()
        case .checks:
            Heading(kicker: "GETTING READY", title: "Getting everything ready.", sub: "\(m.assistantName) is checking your Mac and connected services. You'll only be asked when something needs you; turn off anything you don't want.")
            LiveChecks()
                .onChange(of: m.setupCanFinish && !m.autoVerifyRunning) { _, ready in
                    // All enabled checks verified: move on to the completion screen.
                    if ready, stage == .checks {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { go(.done) }
                    }
                }
        case .done:
            Heading(kicker: m.config.conversationSkipped ? "LIMITED WORKSPACE" : "READY",
                    title: m.config.conversationSkipped ? "Open \(m.assistantName) without Gemini." : "You're ready. Meet \(m.assistantName).",
                    sub: summary)
            ActivationSequence()
            GreetingStatus()
                .onAppear { if m.greetingChannel == nil && m.setupCanFinish { m.speakActivationGreeting() } }
            Text("You can change anything later in Settings, or re-run this setup from Settings → Profile.").font(T.caption).foregroundStyle(T.muted)
        }
    }

    var summary: String {
        var parts: [String] = []
        if m.config.conversationSkipped {
            parts.append("Gemini text conversation is skipped; connect a provider in Settings to enable AI responses.")
        } else if m.verified["setup.gemini.inference"] == "ok" {
            parts.append("Gemini text conversation is verified.")
        } else {
            parts.append("Gemini text conversation still needs verification.")
        }
        if !m.config.selectedCapabilities.contains(.voice) {
            parts.append("Voice is off; text chat remains available.")
        } else {
            let voiceChecks: Set<SetupCheckID> = [.geminiLive, .microphone, .speakerPlayback]
            let voiceReady = voiceChecks.allSatisfy { id in m.setupResults.first(where: { $0.id == id })?.state == .verified }
            parts.append(voiceReady ? "Voice checks are verified." : "Voice is not ready; use text chat and finish voice setup later.")
        }
        if let p = m.config.primary { parts.append("Reasoning: \(p.label)\(m.reasoningReady ? "" : " (not connected yet)").") }
        else if m.geminiInferenceAllowed { parts.append("Reasoning: Gemini text model (no separate engine chosen).") }
        else { parts.append("Reasoning: not configured.") }
        if !m.config.selectedCapabilities.contains(.computerControl) { parts.append("Computer control is off.") }
        else if m.permissions.accessibility != .granted { parts.append("Computer control needs Accessibility.") }
        return parts.joined(separator: " ")
    }
}

/// Compact progress: segmented hairline track plus the current stage name.
struct StageRail: View {
    let current: SetupStage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        HStack(spacing: 12) {
            Text("\(current.rawValue + 1)/\(SetupStage.allCases.count)  ·  \(current.title)")
                .font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(T.muted)
            HStack(spacing: 4) {
                ForEach(SetupStage.allCases, id: \.self) { s in
                    Capsule().fill(s.rawValue <= current.rawValue ? T.pearl.opacity(s == current ? 0.95 : 0.4) : T.pearl.opacity(0.1))
                        .frame(width: s == current ? 22 : 10, height: 3)
                }
            }.animation(reduceMotion ? nil : T.pane, value: current)
        }.accessibilityElement(children: .combine).accessibilityLabel("Step \(current.rawValue + 1) of \(SetupStage.allCases.count): \(current.title)")
    }
}

struct Heading: View {
    let kicker: String, title: String, sub: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(kicker).font(T.footnoteStrong).tracking(2.4).foregroundStyle(T.amber.opacity(0.9))
            Text(title).font(.system(size: 30, weight: .semibold, design: .default))
            Text(sub).font(T.body).foregroundStyle(T.muted).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560, alignment: .leading)
        }
    }
}

struct Bullet: View {
    let icon: String, text: String
    init(_ i: String, _ t: String) { icon = i; text = t }
    var body: some View {
        HStack(spacing: 12) { Image(systemName: icon).frame(width: 20).foregroundStyle(T.pearl.opacity(0.8)); Text(text).font(T.body) }
    }
}

struct LabeledInput: View {
    let label: String; @Binding var text: String; let prompt: String
    @FocusState var f: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(T.caption).foregroundStyle(T.muted)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 15)).focused($f)
                .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: 420)
                .background(T.graphite2.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(f ? T.pearl.opacity(0.45) : T.hairline))
        }
    }
}

struct PointerDemo: View {
    @EnvironmentObject var m: AppModel
    @State var status = ""
    @State var running = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(running ? "Running…" : "Run the demo") { run() }.buttonStyle(PearlButton(prominent: true))
                    .disabled(running || !AXEnvironment.trusted)
                if m.verified["pointer"] == "ok" { StatusPill(text: "Pointed at a real control", tone: .ok) }
            }
            if !AXEnvironment.trusted { Text("Needs Accessibility (previous step).").font(T.caption).foregroundStyle(T.amber) }
            if !PointerBridge.shared.available { Text("The Pointer overlay isn't bundled in this build; the demo will still locate the control.").font(T.caption).foregroundStyle(T.amber) }
            if !status.isEmpty { Text(status).font(T.caption).foregroundStyle(m.verified["pointer"] == "ok" ? T.ok : T.muted) }
        }
    }
    func run() {
        running = true; status = "Opening a scratch TextEdit document…"
        Task {
            let r = await m.runPointerDemo()
            status = r; running = false
        }
    }
}

struct LiveChecks: View {
    @EnvironmentObject var m: AppModel
    @State var results: [SetupCheck] = []
    @State var running = false
    @State var note = ""
    @State private var pendingGeminiTest: SetupCheckID?
    @State private var showFreeTierConfirmation = false
    @State private var showGeminiTestConfirmation = false
    @State private var showDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if m.autoVerifyRunning { ProgressView().controlSize(.small) }
                else { Image(systemName: m.setupCanFinish ? "checkmark.seal.fill" : "sparkles").foregroundStyle(m.setupCanFinish ? T.ok : T.pearl) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.autoVerifyRunning ? (progress < 0.5 ? "Preparing \(m.assistantName)" : "Checking your Mac")
                         : (m.setupCanFinish ? "You're ready. Meet \(m.assistantName)." : (progress >= 0.6 ? "Almost ready" : "Just a few steps")))
                        .font(T.headlineLarge)
                    Text(statusLine).font(T.caption).foregroundStyle(T.muted)
                }
            }.animation(.easeInOut(duration: 0.25), value: m.autoVerifyCurrent)
            ProgressView(value: progress).tint(T.pearl).animation(.easeInOut(duration: 0.4), value: progress)
            // One primary step: the first required item that genuinely needs the user.
            if let r = nextAction {
                VStack(alignment: .leading, spacing: 8) {
                    Text(instruction(r)).font(T.bodyMedium)
                    if r.id == .speakerPlayback && note.hasPrefix("Tone played") {
                        HStack {
                            Button("I heard it") { m.confirmSpeakerHeard(true); note = ""; run() }.buttonStyle(PearlButton(prominent: true))
                            Button("I didn't hear it") { m.confirmSpeakerHeard(false); note = "Check your output device in Voice settings, then play it again." }.buttonStyle(PearlButton())
                        }
                    } else {
                        Button(primaryTitle(r)) { act(r) }.buttonStyle(PearlButton(prominent: true)).disabled(busy)
                    }
                    if r.id == .geminiInference || r.id == .geminiLive { GeminiFreeTierConfirmation() }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(T.graphite2.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
                .transition(.opacity.combined(with: .move(edge: .bottom)))
                .id(r.id)
            }
            if !note.isEmpty && !note.hasPrefix("Tone played") { Text(note).font(T.caption).foregroundStyle(T.muted) }
            section("Required to start using \(m.assistantName)", required)
            section("Optional extras", optional, optional: true)
            Button(showDetails ? "Hide details" : "Show details") { withAnimation { showDetails.toggle() } }
                .buttonStyle(.plain).font(T.caption).foregroundStyle(T.muted)
            if showDetails {
                Text("Checks stay on this Mac. Gemini tests use one short request only after you confirm the Free tier and approve them.").font(T.caption).foregroundStyle(T.muted)
                ForEach(SetupCapability.allCases) { cap in
                    Toggle(isOn: Binding(get: { m.config.selectedCapabilities.contains(cap) },
                                         set: { on in
                                             m.configure {
                                                 var selected = SetupReadiness.enabling(cap, on, in: $0.selectedCapabilities)
                                                 if cap == .conversation {
                                                     $0.conversationSkipped = !on
                                                     if !on { selected.remove(.voice) }
                                                 } else if cap == .voice && on {
                                                     $0.conversationSkipped = false
                                                     selected.insert(.conversation)
                                                 }
                                                 $0.enabledCapabilities = selected
                                             }
                                             if !running { run() }
                                         })) {
                        let selected = m.config.selectedCapabilities.contains(cap)
                        Text(cap.title + (cap.isOptional ? " (optional)" : (selected ? "" : " (disabled)"))).font(T.caption)
                    }.toggleStyle(.checkbox)
                }
                Button(busy ? "Checking…" : "Check everything again") { run() }.buttonStyle(PearlButton()).disabled(busy)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: nextAction?.id)
        .onAppear { m.permissions.refresh(); autoRun() }
        // Returning from System Settings (a permission grant, pairing, sign-in) resumes automatically.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in autoRun() }
        .onReceive(m.$setupResults) { results = $0 }
        .alert("Confirm Gemini Free Tier", isPresented: $showFreeTierConfirmation) {
            Button("Cancel", role: .cancel) { pendingGeminiTest = nil }
            Button("I checked this project") {
                m.setGeminiFreeTierConfirmed(true)
                run()
            }
        } message: {
            Text("Confirm in Google AI Studio that this key's project is on the Free tier. This records your confirmation only; quotas can still be exhausted, and Thozha will not enable paid fallback.")
        }
        .alert("Run one Gemini test request?", isPresented: $showGeminiTestConfirmation) {
            Button("Cancel", role: .cancel) { pendingGeminiTest = nil }
            Button("Run one Free-tier test") {
                guard let check = pendingGeminiTest else { return }
                running = true
                Task {
                    if check == .geminiInference { await m.runGeminiInferenceSetupTest() }
                    else if check == .geminiLive { await m.runGeminiLiveSetupTest() }
                    results = m.setupResults
                    running = false
                    pendingGeminiTest = nil
                }
            }
        } message: {
            Text(pendingGeminiTest == .geminiInference
                 ? "This sends a short READY test using this Gemini key. If compatible Gemini fallback is enabled, it may try another Gemini model in the same project. No conversation context or other provider is used; requests consume this project's Free-tier quota."
                 : "This starts one short Gemini Live session, sends a fixed introduction prompt (no microphone audio), and plays its response. It uses this project's Free-tier quota.")
        }
    }
    func label(_ s: SetupCheckState) -> String {
        switch s { case .verified: "Verified"; case .actionRequired: "Action required"; case .failed: "Failed"; case .skipped: "Skipped" }
    }
    func icon(_ s: SetupCheckState) -> String {
        switch s { case .verified: "checkmark.circle.fill"; case .actionRequired: "exclamationmark.circle"; case .failed: "xmark.circle.fill"; case .skipped: "minus.circle" }
    }
    func color(_ s: SetupCheckState) -> Color {
        switch s { case .verified: T.ok; case .actionRequired: T.amber; case .failed: T.danger; case .skipped: T.muted }
    }
    func act(_ r: SetupCheck) {
        switch r.id {
        case .microphone:
            if m.permissions.microphone != .granted {
                if m.permissions.microphone == .denied { m.permissions.openSettings("Privacy_Microphone") }
                else { m.permissions.requestMicrophone() }
            } else {
                m.toggleMicTest()
                results = m.setupResults
            }
        case .accessibility:
            if m.permissions.accessibility != .granted {
                m.permissions.requestAccessibility(); m.permissions.openSettings("Privacy_Accessibility")
            } else {
                running = true
                Task { note = await m.runPointerDemo(); results = await m.runSetupChecks(); running = false }
            }
        case .automation:
            if m.permissions.automation != .granted { m.permissions.requestAutomation() }
            else {
                running = true
                Task { note = await m.runAutomationSetupTest(); results = await m.runSetupChecks(); running = false }
            }
        case .screenRecording:
            if m.permissions.screenRecording != .granted { m.permissions.requestScreenRecording() }
            else {
                running = true
                Task { note = await m.runScreenRecordingSetupTest(); results = await m.runSetupChecks(); running = false }
            }
        case .speakerPlayback: Task { note = await m.playSpeakerTest() }
        case .codingAgent:
            running = true
            Task { note = await m.runCodingSetupTest(); results = await m.runSetupChecks(); running = false }
        case .browserCompanion:
            running = true
            Task { note = await m.runBrowserSetupTest(); results = await m.runSetupChecks(); running = false }
        case .geminiInference, .geminiLive:
            pendingGeminiTest = r.id
            if m.config.geminiFreeTierConfirmed == true { showGeminiTestConfirmation = true }
            else { showFreeTierConfirmation = true }
        default: run()
        }
    }
    var busy: Bool { running || m.autoVerifyRunning }
    var required: [SetupCheck] {
        results.filter { m.config.selectedCapabilities.contains($0.capability) && !$0.capability.isOptional && $0.state != .skipped }
    }
    var optional: [SetupCheck] {
        results.filter { !m.config.selectedCapabilities.contains($0.capability) || $0.capability.isOptional }
    }
    var progress: Double {
        let r = required; guard !r.isEmpty else { return 0 }
        return Double(r.filter { $0.state == .verified }.count) / Double(r.count)
    }
    /// The first required item that needs the user, in a natural order.
    var nextAction: SetupCheck? {
        guard !m.autoVerifyRunning else { return nil }
        let order: [SetupCheckID] = [.accessibility, .automation, .screenRecording, .microphone, .speakerPlayback,
                                     .geminiCredential, .geminiInference, .geminiLive]
        return order.lazy.compactMap { id in self.required.first { $0.id == id && ($0.state == .actionRequired || $0.state == .failed) } }.first
    }
    func instruction(_ r: SetupCheck) -> String {
        let granted: Bool
        switch r.id {
        case .accessibility: granted = m.permissions.accessibility == .granted
        case .automation: granted = m.permissions.automation == .granted
        case .screenRecording: granted = m.permissions.screenRecording == .granted
        case .microphone: granted = m.permissions.microphone == .granted
        default: granted = true
        }
        if r.state == .failed { return r.detail }
        switch r.id {
        case .accessibility where !granted: return "Grant Accessibility in System Settings, then return here. \(m.assistantName) will continue on its own."
        case .automation where !granted: return "Allow \(m.assistantName) to work with Finder and other apps, then return here."
        case .screenRecording where !granted: return "Grant Screen Recording in System Settings, then return here. You may need to reopen \(m.assistantName)."
        case .microphone where !granted: return "Allow microphone access so you can talk to \(m.assistantName)."
        case .microphone: return "Speak a short sentence to test your microphone. Nothing is recorded or sent."
        case .speakerPlayback: return "Play the speaker tone and confirm you heard it."
        case .geminiCredential: return "Add your Gemini API key in the Conversation step so \(m.assistantName) can think and talk."
        case .geminiInference, .geminiLive: return "Confirm your Gemini Free tier and run one short test request."
        default: return r.detail
        }
    }
    func primaryTitle(_ r: SetupCheck) -> String {
        if r.id == .microphone && m.micTesting { return "Stop microphone test" }
        if r.id == .speakerPlayback { return m.speakerTesting ? "Playing…" : "Play speaker tone" }
        return r.state == .failed ? "Try again" : (r.actionTitle ?? "Continue")
    }
    @ViewBuilder func section(_ title: String, _ rows: [SetupCheck], optional: Bool = false) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title.uppercased()).font(T.footnoteStrong).kerning(1.2).foregroundStyle(T.muted)
                ForEach(rows) { r in
                    let checking = m.autoVerifyCurrent == r.id
                    HStack(spacing: 8) {
                        Group {
                            if checking { ProgressView().controlSize(.mini) }
                            else { Image(systemName: optional && r.state != .verified ? "circle.dashed" : icon(r.state))
                                    .foregroundStyle(optional && r.state != .verified ? T.muted : color(r.state)) }
                        }.frame(width: 16)
                        Text(rowTitle(r)).font(T.calloutMedium)
                        Spacer()
                        Text(checking ? "Checking…" : rowStatus(r, optional: optional)).font(T.caption).foregroundStyle(T.muted)
                        if optional, !checking, r.state != .verified, r.state != .skipped, showDetails, let a = r.actionTitle {
                            Button(a) { act(r) }.buttonStyle(.plain).font(T.caption).foregroundStyle(T.pearl).disabled(busy)
                        }
                    }
                    if showDetails && !checking { Text(r.detail).font(T.caption).foregroundStyle(T.muted).padding(.leading, 24) }
                }
                if optional { Text("Optional — connect these any time from Settings. They never block setup.").font(T.caption).foregroundStyle(T.muted) }
            }.transition(.opacity)
        }
    }
    func rowTitle(_ r: SetupCheck) -> String {
        switch r.id {
        case .geminiCredential: "Gemini key"; case .geminiInference: "Gemini reasoning"; case .geminiLive: "Live voice"
        case .microphone: "Microphone"; case .speakerPlayback: "Speaker"; case .accessibility: "See and use on-screen controls"
        case .automation: "Work with your apps"; case .screenRecording: "Visual help"
        case .browserCompanion: "Browser companion"; case .codingAgent: "Coding agent"
        }
    }
    func rowStatus(_ r: SetupCheck, optional: Bool) -> String {
        if optional && r.state != .verified { return r.state == .skipped ? "Skipped" : "Set up later" }
        if m.autoVerifyRunning && SetupAutoVerification.isRunnable(r) && AppModel.autoVerifiableChecks.contains(r.id) { return "Queued" }
        return label(r.state)
    }
    var statusLine: String {
        if let c = m.autoVerifyCurrent {
            switch c {
            case .accessibility: return "Confirming Thozha can see on-screen controls…"
            case .automation: return "Asking Finder a harmless question to confirm app automation…"
            case .screenRecording: return "Reading a private test window to confirm visual help…"
            case .codingAgent: return "Checking your coding engine sign-in and sandbox…"
            case .browserCompanion: return "Waiting for the browser companion to check in…"
            default: return "Checking…"
            }
        }
        if m.autoVerifyRunning { return "Thozha is checking your Mac and connected services." }
        if m.setupCanFinish { return "Everything \(m.assistantName) needs is verified. Optional extras can wait." }
        let pending = required.filter { $0.state == .actionRequired || $0.state == .failed }.count
        return pending == 0 ? "\(m.assistantName) is checking your Mac and connected services." : "\(pending) step\(pending == 1 ? "" : "s") left. \(m.assistantName) continues automatically after each one."
    }
    /// Starts (or restarts) automatic sequential verification of safe checks.
    func autoRun() { Task { await m.autoVerifySetup(); results = m.setupResults } }
    func run() { autoRun() }
}

// MARK: - Settings

enum SettingsSection: String, CaseIterable, Identifiable {
    case profile = "Profile", conversation = "Conversation", reasoning = "Reasoning", voice = "Voice & audio",
         pointer = "Pointer", browser = "Browser companion", permissions = "Permissions", privacy = "Privacy & memory", usage = "Usage & limits",
         intelligence = "Intelligence mode"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .profile: "person.crop.circle"; case .conversation: "sparkles"; case .reasoning: "cpu"; case .voice: "waveform"
        case .pointer: "cursorarrow.motionlines"; case .browser: "puzzlepiece.extension"; case .permissions: "lock.shield"
        case .privacy: "hand.raised"; case .usage: "gauge.with.dots.needle.33percent"; case .intelligence: "dial.medium"
        }
    }
    var group: String {
        switch self {
        case .profile, .conversation, .reasoning, .intelligence: "General"
        case .voice, .pointer, .browser: "Experience"
        case .permissions, .privacy, .usage: "Trust"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @State var section: SettingsSection = .profile
    @State var limit = 10.0
    @Namespace private var settingsNS
    @AppStorage("pointerSize") var psize = 1.0
    @AppStorage("pointerGlow") var pglow = 0.7
    @AppStorage("pointerSpeed") var pspeed = 1.0
    @AppStorage("pointerTrail") var ptrail = true
    @AppStorage("pointerPanel") var ppanel = true
    @AppStorage("pointerReduceMotion") var preduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings").font(.system(size: 22, weight: .semibold, design: .rounded)).padding(.bottom, 12).padding(.horizontal, 6)
                ForEach(["General", "Experience", "Trust"], id: \.self) { g in
                    SectionHeader(text: g).padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3)
                    ForEach(SettingsSection.allCases.filter { $0.group == g }) { s in
                        NavRow(title: s.rawValue, icon: s.icon, selected: section == s, ns: settingsNS) { section = s }
                    }
                }
                Spacer()
            }.frame(width: 230).padding(.horizontal, 12).padding(.top, 30).padding(.bottom, 14)
            .background(T.graphite.opacity(0.35))
            Rectangle().fill(T.hairline).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { page }.padding(28).frame(maxWidth: 760, alignment: .leading)
                    .glassSurface(radius: 20, elevation: 0.5).padding(24)
                    .id(section)
                    .transition(.opacity)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(PageCanvas())
        .motion(T.pane, value: section)
        .onAppear { limit = m.ledger.limitUSD; m.permissions.refresh() }
    }

    @ViewBuilder var page: some View {
        switch section {
        case .profile:
            Heading(kicker: "PROFILE", title: "Identity", sub: "Developed and maintained by Vijay Raghavan P. The underlying models are provided by the engines you connect.")
            LabeledInput(label: "Assistant name", text: Binding(get: { m.config.assistantName }, set: { v in m.configure { $0.assistantName = v } }), prompt: "Thozha")
            LabeledInput(label: "Your name", text: Binding(get: { m.config.userName }, set: { v in m.configure { $0.userName = v } }), prompt: "")
            HStack {
                Button("Repair Setup") { m.repairSetup() }.buttonStyle(PearlButton(prominent: true))
                Button("Run setup again") { m.restartOnboarding() }.buttonStyle(PearlButton())
            }
            Text("Repair Setup rechecks permissions and devices. Both keep your conversations, memory, keys and skills.").font(T.caption).foregroundStyle(T.muted)
        case .conversation:
            Heading(kicker: "GEMINI", title: "General reasoning & Live voice", sub: "Gemini handles general conversation and computer objectives. The same configured API key also enables Gemini Live voice.")
            QuickGeminiConnect()
            if m.hasGeminiKey { GeminiFreeTierConfirmation() }
            Picker("Live model", selection: Binding(get: { m.config.liveModel }, set: { v in m.configure { $0.liveModel = v } })) {
                Text("Gemini 4 Live (current)").tag("models/gemini-4-live")
                Text("Gemini 3.8 Live").tag("models/gemini-3.8-live")
                Text("Gemini 3.1 Flash Live (preview)").tag("models/gemini-3.1-flash-live-preview")
                Text("Gemini 2.5 Flash native audio").tag("models/gemini-2.5-flash-native-audio-preview-09-2025")
            }.frame(width: 420)
            Text("Status: \(m.voiceStatus)").font(T.caption).foregroundStyle(T.muted)
        case .reasoning:
            Heading(kicker: "REASONING", title: "Reasoning engines", sub: "Gemini handles general conversation and computer objectives. The selected engine remains available for dedicated coding; fallback is used only when enabled.")
            ReasoningCards()
            if let p = m.config.primary { ReasoningAuthPanel(choice: p, role: "Primary") }
            if let s = m.config.secondary { ReasoningAuthPanel(choice: s, role: "Secondary") }
        case .voice:
            Heading(kicker: "VOICE & AUDIO", title: "How \(m.assistantName) sounds", sub: "You can also just say “use a feminine voice” or “speak in Tamil”.")
            VoicePicker()
            AudioPanel()
        case .pointer:
            Heading(kicker: "POINTER", title: "Thozha Pointer", sub: PointerBridge.shared.available ? "Overlay bundled." : "Overlay not bundled in this build.")
            Slider(value: $psize, in: 0.6...2) { Text("Size") }.onChange(of: psize) { _, v in PointerBridge.shared.configure(["size": v]) }
            Slider(value: $pglow, in: 0...1) { Text("Glow") }.onChange(of: pglow) { _, v in PointerBridge.shared.configure(["glow": v]) }
            Slider(value: $pspeed, in: 0.3...3) { Text("Speed") }.onChange(of: pspeed) { _, v in PointerBridge.shared.configure(["speed": v]) }
            Toggle("Show pointer during tasks", isOn: Binding(get: { PointerBridge.shared.enabled }, set: { PointerBridge.shared.enabled = $0 }))
            Toggle("Trail", isOn: $ptrail).onChange(of: ptrail) { _, v in PointerBridge.shared.configure(["trail": v]) }
            Toggle("Instruction panel", isOn: $ppanel).onChange(of: ppanel) { _, v in PointerBridge.shared.configure(["panel": v]) }
            Toggle("Reduce motion", isOn: $preduce).onChange(of: preduce) { _, v in PointerBridge.shared.configure(["reduce_motion": v]) }
            PointerDemo()
        case .browser:
            Heading(kicker: "BROWSER COMPANION", title: "Browser connection", sub: "Pair the exact extension in the browser profile you want Thozha to use. Tasks run through the shared objective engine while the extension is connected.")
            Text(m.browserPairing.isPaired
                 ? (m.browserCommands.connected ? "Browser companion connected." : "Paired, but the extension has not checked in recently; browser tasks will not dispatch.")
                 : m.browserBridgeStatus).font(T.body)
            Text(m.browserPairing.isPaired ? "Paired" : "Not paired").font(T.caption).foregroundStyle(m.browserPairing.isPaired ? T.ok : T.muted)
            if let code = m.browserPairingCode, !m.browserPairing.isPaired {
                Text(code).font(.system(size: 28, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("Enter this one-time code in the Thozha extension popup within five minutes. It is not a provider credential.").font(T.caption).foregroundStyle(T.muted)
            }
            HStack {
                Button("Generate pairing code") { m.createBrowserPairingCode() }.buttonStyle(PearlButton(prominent: true)).disabled(m.browserPairing.isPaired || m.nativeMessagingServer == nil)
                if m.browserPairing.isPaired { Button("Unpair") { m.unpairBrowser() }.buttonStyle(PearlButton()) }
            }
            Text("Page access requires the extension's active-tab grant or a user-granted permission for that site. Listing and switching tabs requires the optional tabs permission. Thozha checks page actions against fresh observations and reports when permissions prevent verification.").font(T.caption).foregroundStyle(T.muted)
        case .permissions:
            Heading(kicker: "PERMISSIONS", title: "macOS permissions", sub: "Detected live from macOS.")
            PermissionsPanel(p: m.permissions)
        case .privacy:
            let keyStorage = m.usingDevelopmentCredentials
                ? "Development API keys are unencrypted in \((m.secrets as? DevelopmentSecretStore)?.fileURL.path ?? m.paths.file(DevelopmentSecretStore.fileName).path)."
                : "Keys live in the Keychain under \(AppPaths.bundleID).credentials."
            Heading(kicker: "PRIVACY & MEMORY", title: "Your data", sub: "Stored only in \(m.paths.root.path). \(keyStorage)")
            Text("Memory items: \(m.memory.all.count). Edit them in Memory. Instructions never grant permissions.").font(T.body)
            AppPermissionsPanel()
            DevelopmentCredentialsPanel()
            Button("Reveal data folder") { NSWorkspace.shared.activateFileViewerSelecting([m.paths.root]) }.buttonStyle(PearlButton())
        case .intelligence:
            IntelligenceModePanel()
            CompanionPanel()
        case .usage:
            Heading(kicker: "USAGE", title: "Spending", sub: "Estimates from token counts; your provider's bill is authoritative.")
            let u = m.ledger.current()
            Text("\(u.calls) calls · \(u.tokensIn) in / \(u.tokensOut) out tokens · ≈ $\(String(format: "%.3f", m.ledger.estimatedUSD()))")
            Text("\(u.measured) measured · \(u.estimated) estimated · \(u.live) Live session calls").font(T.caption).foregroundStyle(T.muted)
            Stepper("Monthly limit: $\(Int(limit))", value: $limit, in: 1...200).onChange(of: limit) { _, v in m.ledger.limitUSD = v }
        }
    }
}

/// Tier-2 fast planner controls. Off by default; any billable use needs an explicit cap.
struct FastPlannerPanel: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let c = m.fastPlannerConfig
        VStack(alignment: .leading, spacing: 8) {
            Text("FAST PLANNER (ORDINARY DESKTOP TASKS)").font(T.caption).foregroundStyle(T.muted)
            Picker("Planner for ordinary tasks", selection: Binding(get: { c.mode }, set: { v in m.configure { $0.fastPlanner = { var x = $0.fastPlanner ?? FastPlannerConfig(); x.mode = v; return x }($0) } })) {
                Text("Off — use \(m.providerName) for everything").tag(FastPlannerConfig.Mode.off)
                Text("Gemini (billed to your Gemini key)").tag(FastPlannerConfig.Mode.gemini)
            }
            if c.mode == .gemini {
                Stepper("Daily request cap: \(c.dailyCallCap)", value: Binding(get: { c.dailyCallCap }, set: { v in m.configure { $0.fastPlanner = { var x = $0.fastPlanner ?? FastPlannerConfig(); x.dailyCallCap = max(0, v); return x }($0) } }), in: 0...500, step: 10)
                Toggle("Hand off to \(m.providerName) if the fast planner fails or hits the cap", isOn: Binding(get: { c.escalateToPrimary }, set: { v in m.configure { $0.fastPlanner = { var x = $0.fastPlanner ?? FastPlannerConfig(); x.escalateToPrimary = v; return x }($0) } }))
                Text("Used today: \(m.fastPlannerBudget.usedToday) of \(c.dailyCallCap). Model: \(c.model).\(m.hasGeminiKey ? "" : " No Gemini key — fast planner inactive.")")
                    .font(T.caption).foregroundStyle(c.dailyCallCap == 0 ? .orange : T.muted)
            }
        }
    }
}

/// Shown only when the development credential backend is active or was requested and rejected.
struct DevelopmentCredentialsPanel: View {
    @EnvironmentObject var m: AppModel
    @State private var status = ""
    @State private var busy = false
    var body: some View {
        switch m.credentialMode {
        case .keychain: EmptyView()
        case .rejected(let why): Text(why).font(T.caption).foregroundStyle(T.danger)
        case .development:
            let credentialPath = (m.secrets as? DevelopmentSecretStore)?.fileURL.path
                ?? m.paths.file(DevelopmentSecretStore.fileName).path
            GlassCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("⚠︎ Development credential storage is ON").font(T.headline).foregroundStyle(T.danger)
                    Text("API keys are stored UNENCRYPTED in \(credentialPath) (0600). Use personal development keys only. Release builds refuse this mode. Codex/Claude CLI logins are unaffected.")
                        .font(T.caption).foregroundStyle(T.muted)
                    HStack {
                        Button(busy ? "Working…" : "Copy keys from Keychain (one time)") {
                            busy = true
                            Task { let c = await m.migrateKeychainToDevelopmentStore(); status = c.isEmpty ? "Nothing copied (keys already present, absent, or access declined)." : "Copied: \(c.joined(separator: ", ")). Keychain entries kept."; busy = false }
                        }.buttonStyle(PearlButton()).disabled(busy)
                        Button("Copy keys to Keychain (keep development file)") {
                            busy = true
                            Task {
                                let r = await m.migrateDevelopmentStoreToKeychain()
                                var parts: [String] = []
                                if !r.copied.isEmpty { parts.append("Copied: \(r.copied.joined(separator: ", "))") }
                                if !r.existing.isEmpty { parts.append("Existing Keychain entries left unchanged: \(r.existing.joined(separator: ", "))") }
                                if !r.failed.isEmpty { parts.append("Keychain write failed for: \(r.failed.joined(separator: ", "))") }
                                if parts.isEmpty { parts.append("No development keys found.") }
                                status = parts.joined(separator: ". ") + ". The development file was retained; disable development storage and relaunch to use Keychain."
                                busy = false
                            }
                        }.buttonStyle(PearlButton()).disabled(busy)
                    }
                    if !status.isEmpty { Text(status).font(T.caption).foregroundStyle(T.muted) }
                }
            }
        }
    }
}

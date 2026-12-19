import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ThozhaCore
import ThozhaAX

enum Pane: String, CaseIterable, Identifiable {
    case chat = "Home", browser = "Browser", activity = "Activity", projects = "Projects", skills = "Skills", memory = "Memory", meetings = "Meetings",
         routines = "Routines", settings = "Settings", license = "License", diagnostics = "Diagnostics"
    var id: String { rawValue }
    var icon: String {
        switch self { case .chat: "circle.hexagongrid"; case .browser: "safari"; case .activity: "bolt"; case .projects: "folder"; case .skills: "wand.and.stars"
        case .memory: "brain"; case .meetings: "person.2.wave.2"; case .routines: "calendar.badge.clock"; case .settings: "gearshape"; case .license: "key"; case .diagnostics: "stethoscope" }
    }
}

struct Workspace: View {
    @EnvironmentObject var m: AppModel
    @State var pane: Pane = .chat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var persistenceMessages: [String] = []
    @State private var reactorHandoff = false
    @State private var reactorHandoffEnding = false
    var body: some View {
        workspaceContent
            .overlay { if reactorHandoff { ReactorHandoff(model: m, ending: reactorHandoffEnding) } }
            .onAppear(perform: configureWorkspace)
            .onReceive(NotificationCenter.default.publisher(for: .thozhaActivated)) { _ in startReactorHandoff() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ThozhaPersistenceFailure"))) { _ in
                DispatchQueue.main.async { persistenceMessages = PersistenceHealth.shared.messages }
            }
    }

    private var workspaceContent: some View {
        VStack(spacing: 0) {
            if !persistenceMessages.isEmpty {
                Text(persistenceMessages.joined(separator: "\n") + " Recent changes may not survive a restart. Check Diagnostics and preserve your data before repair.")
                    .font(T.caption).foregroundStyle(T.pearl).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading).background(T.danger.opacity(0.35))
            }
            if !m.onboarded { Onboarding().transition(.opacity.combined(with: .scale(scale: 1.02))) } else {
                HStack(spacing: 0) {
                    Sidebar(pane: $pane).frame(width: 220).zIndex(1)
                        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ThozhaOpenSettings"))) { _ in pane = .settings }
                        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("ThozhaOpenActivity"))) { _ in pane = .activity }
                    Rectangle().fill(T.hairline).frame(width: 1)
                    ZStack {
                        BrowserView().opacity(pane == .browser ? 1 : 0).allowsHitTesting(pane == .browser).accessibilityHidden(pane != .browser)
                        Group {
                        switch pane {
                        case .chat: ChatView()
                        case .browser: Color.clear
                        case .activity: ActivityView()
                        case .projects: ProjectsView()
                        case .skills: SkillsView()
                        case .memory: MemoryView()
                        case .meetings: MeetingView()
                        case .routines: ScrollView { RoutinesPanel().padding(20) }
                        case .settings: SettingsView()
                        case .license: LicenseView()
                        case .diagnostics: DiagnosticsView()
                        }
                        }.id(pane).transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 4)))
                        .background(pane == .browser ? Color.clear : T.black).opacity(pane == .browser ? 0 : 1).allowsHitTesting(pane != .browser)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(T.black).foregroundStyle(T.pearl)
        .animation(T.spring, value: m.onboarded)
        .animation(reduceMotion ? nil : T.pane, value: pane)
        .background { if FramePacingMonitor.enabled { FramePacingProbe().frame(width: 0, height: 0) } }
        .onReceive(BrowserStore.shared.$wantsFront.dropFirst()) { _ in pane = .browser }
        .onChange(of: pane) { _, p in WorkspaceLedger.shared.setFront(browserVisible: p == .browser, nativeApp: p == .browser ? nil : "Thozha \(p.rawValue)") }
        .frame(minWidth: 860, minHeight: 560)
    }

    private func configureWorkspace() {
        persistenceMessages = PersistenceHealth.shared.messages
        AppModelHandle.shared.model = m
        BrowserStore.shared.configure(root: m.paths.root)
        DreamController.shared.configure(root: m.paths.root, model: m)
    }

    private func startReactorHandoff() {
        guard !reduceMotion else { return }
        reactorHandoff = true
        withAnimation(.easeInOut(duration: 0.9)) { reactorHandoffEnding = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) {
            reactorHandoff = false
            reactorHandoffEnding = false
        }
    }
}

private struct ReactorHandoff: View {
    @ObservedObject var model: AppModel
    let ending: Bool

    var body: some View {
        GeometryReader { geometry in
            IntelligenceCoreView(state: coreState)
                .frame(width: ending ? 190 : min(560, geometry.size.width * 0.7),
                       height: ending ? 190 : min(560, geometry.size.height * 0.9))
                .scaleEffect(ending ? 0.32 : 1)
                .position(x: ending ? 102 : geometry.size.width / 2,
                          y: ending ? 52 : geometry.size.height / 2)
                .opacity(ending ? 0 : 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var coreState: CoreState {
        let permissions = [model.permissions.accessibility, model.permissions.microphone,
                           model.permissions.automation, model.permissions.notifications]
        let granted = permissions.filter { $0 == .granted }.count
        return CoreState(stage: 9, connected: model.reasoningReady ? 2 : 1,
                         capabilities: granted, setupProgress: model.setupCanFinish ? 1 : 0, reveal: 1)
    }
}

struct Sidebar: View {
    @EnvironmentObject var m: AppModel
    @Binding var pane: Pane
    @State var query = ""
    @State private var hoveredPane: Pane?
    @Namespace private var selectionNS
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(LinearGradient(colors: [T.pearl, T.pearl.opacity(0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 9, height: 9)
                Text(m.assistantName).font(T.headlineLarge).tracking(0.4)
                Spacer()
                Button { m.newConversation(); pane = .chat } label: { Image(systemName: "square.and.pencil") }
                    .buttonStyle(.plain).foregroundStyle(T.muted).help("New conversation (⌘N)").keyboardShortcut("n", modifiers: .command)
            }.padding(.top, 40).padding(.horizontal, 6)
            let working = m.tasks.all.contains(where: { $0.parentID == nil && !$0.state.isTerminal })
            ForEach(Self.groups, id: \.0) { group in
                VStack(alignment: .leading, spacing: 1) {
                    if !group.0.isEmpty { SectionHeader(text: group.0).padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 3) }
                    ForEach(group.1) { p in
                        NavRow(title: p.rawValue, icon: p.icon, selected: pane == p, badge: p == .activity && working, ns: selectionNS) { pane = p }
                    }
                }
            }
            if pane == .chat {
                SectionHeader(text: "Conversations").padding(.top, 12).padding(.horizontal, 6)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(T.subhead).foregroundStyle(T.muted)
                    TextField("Search", text: $query).textFieldStyle(.plain).font(T.callout)
                }.padding(.horizontal, 8).padding(.vertical, 6)
                    .background(T.wash(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(m.revision >= 0 ? m.conversations.search(query).filter { !$0.archived } : []) { c in
                            Button { m.select(c.id) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.title).lineLimit(1).truncationMode(.tail).font(.system(size: 12.5, weight: c.id == m.currentID ? .medium : .regular))
                                    Text(c.messages.last.map { $0.at.formatted(.relative(presentation: .named)) } ?? "Empty")
                                        .font(T.footnote).foregroundStyle(T.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
                                    .background(c.id == m.currentID ? T.wash(0.07) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }.buttonStyle(.plain)
                            .contextMenu {
                                Button("Archive") { m.conversations.setArchived(c.id, true); m.currentID = m.conversations.currentOrFirst().id; m.refresh() }
                                Button("Delete", role: .destructive) { m.conversations.delete(c.id); m.currentID = m.conversations.currentOrFirst().id; m.refresh() }
                            }
                        }
                    }
                }
            }
            Spacer()
        }.padding(.horizontal, 10).padding(.bottom, 12)
        .animation(reduceMotion ? nil : T.pane, value: pane)
        .background { SidebarMaterial() }
    }
    static let groups: [(String, [Pane])] = [
        ("", [.chat, .browser, .activity, .projects]),
        ("Intelligence", [.memory, .skills, .routines, .meetings]),
        ("System", [.settings, .license, .diagnostics]),
    ]
}

/// Native sidebar vibrancy behind navigation; opaque under Reduce Transparency.
private struct SidebarMaterial: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var body: some View {
        if reduceTransparency { T.graphite } else {
            VisualEffect(material: .sidebar).overlay(T.graphite.opacity(0.35))
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = material; v.blendingMode = .behindWindow; v.state = .followsWindowActiveState; return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct ChatHeader: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        let running = m.revision >= 0 ? m.tasks.all.filter { $0.parentID == nil && !$0.state.isTerminal }.count : 0
        HStack(spacing: 10) {
            Text(m.current?.title ?? "New conversation").font(T.headlineLarge).lineLimit(1)
            Spacer()
            if running > 0 {
                HeaderChip(text: "\(running) running", icon: "bolt.fill", tint: T.amber).transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            // Real provider currently answering (from the configured, verified provider object).
            HeaderChip(text: m.providerName, icon: "cpu").help("Reasoning engine answering in this chat")
            HeaderChip(text: m.hasGeminiKey ? "Gemini Live" : "Voice off", icon: m.voiceOn ? "waveform" : "mic.slash", tint: m.voiceOn ? T.pearl : T.muted)
        }.padding(.horizontal, 28).padding(.vertical, 14)
        .motion(T.morph, value: running)
        .overlay(alignment: .bottom) { LinearGradient(colors: [T.hairline, .clear], startPoint: .leading, endPoint: .trailing).frame(height: 1) }
    }
}

struct ChatWelcome: View {
    @EnvironmentObject var m: AppModel
    var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let g = h < 5 ? "Hello" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening"
        return m.config.userName.isEmpty ? g : "\(g), \(m.config.userName)"
    }
    var running: [TaskRecord] { _ = m.revision; return m.tasks.all.filter { $0.parentID == nil && !$0.state.isTerminal } }
    var recent: [Conversation] { _ = m.revision; return Array(m.conversations.search("").filter { !$0.archived && !$0.messages.isEmpty && $0.id != m.currentID }.prefix(3)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VoiceOrb(levels: m.levels, phase: m.voicePhase, size: 44).padding(.bottom, 4)
            Text(greeting).font(.system(size: 34, weight: .semibold, design: .rounded)).tracking(-0.6)
                .foregroundStyle(LinearGradient(colors: [T.pearl, T.pearl.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
            Text("Speak, type, or hand off a task. Work continues in the background while you talk.").font(.system(size: 15)).foregroundStyle(T.muted)
            HStack(spacing: 8) {
                ForEach(Self.starters, id: \.0) { s in
                    Button { m.draft = s.1 } label: { Label(s.0, systemImage: s.2).font(T.calloutMedium).padding(.horizontal, 12).padding(.vertical, 8).glassSurface(radius: 10, elevation: 0.3) }
                        .buttonStyle(.plain)
                }
            }
            if !running.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionHeader(text: "Working on")
                    ForEach(running.prefix(3)) { t in
                        HStack(spacing: 8) { Circle().fill(stateColour(t.state.rawValue)).frame(width: 6, height: 6); Text(t.objective).lineLimit(1).font(T.body) }
                    }
                }
            }
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    SectionHeader(text: "Pick up where you left off")
                    ForEach(recent) { c in
                        Button { m.select(c.id) } label: { Text(c.title).font(T.body).lineLimit(1) }.buttonStyle(.plain).foregroundStyle(T.pearl.opacity(0.85))
                    }
                }
            }
            if let t = BrowserStore.shared.current, t.url != nil, !t.isPrivate {
                Button { m.draft = "What is this page about: \(t.title)?" } label: { Label("Ask about “\(t.title.prefix(40))”", systemImage: "safari") }
                    .buttonStyle(.plain).font(T.callout).foregroundStyle(T.muted)
            }
        }.padding(48).frame(maxWidth: 640, maxHeight: .infinity, alignment: .leading).frame(maxWidth: .infinity)
    }
    /// Prompt starters only fill the composer; nothing runs until the user sends.
    static let starters: [(String, String, String)] = [
        ("Research", "Research and summarise ", "doc.text.magnifyingglass"),
        ("Do on my Mac", "On my Mac, ", "macwindow"),
        ("Browse", "Open the browser and ", "safari"),
    ]
}

struct ChatView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            ChatHeader()
            if m.current?.messages.isEmpty ?? true { ChatWelcome() } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(m.current?.messages ?? []) { msg in
                                MessageRow(message: msg, assistantName: m.assistantName).id(msg.id)
                                    .transition(.opacity.combined(with: .offset(y: 6)))
                            }
                            if let partial = m.streamingText, !partial.isEmpty {
                                MessageRow(message: Message(role: .assistant, text: partial), assistantName: m.assistantName)
                                    .id("streaming")
                            } else if m.busy {
                                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("\(m.assistantName) is thinking…").font(T.caption).foregroundStyle(T.muted) }
                                    .id("thinking")
                            }
                        }.frame(maxWidth: 760).padding(.horizontal, 28).padding(.vertical, 22).frame(maxWidth: .infinity)
                    }.onChange(of: m.current?.messages.count) { _, _ in
                        if let last = m.current?.messages.last { withAnimation(T.spring) { proxy.scrollTo(last.id, anchor: .bottom) } }
                    }
                }
            }
            HStack(spacing: 10) {
                TextField(m.hasAnyKey || m.config.primary != nil ? "Message \(m.assistantName)" : "Connect an engine in Settings to start", text: $m.draft, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain).font(.system(size: 14)).onSubmit { m.send() }
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.send() } label: { Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
                    .background(m.draft.isEmpty ? T.graphite2 : T.pearl, in: Circle()).foregroundStyle(m.draft.isEmpty ? T.muted : T.black) }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: []).disabled(m.draft.isEmpty || m.busy).accessibilityLabel("Send")
                Button { m.toggleVoice() } label: {
                    VoiceOrb(levels: m.levels, phase: m.voicePhase)
                }.buttonStyle(.plain).help(m.voiceStatus)
                    .accessibilityLabel(m.voiceOn ? "Stop voice" : "Start voice")
            }.padding(.horizontal, 16).padding(.vertical, 12)
            .glassSurface(radius: 18, elevation: 0.8)
            .overlay(LiveRim(levels: m.levels, active: m.voiceOn))
            .frame(maxWidth: 760).padding(.horizontal, 28).padding(.bottom, 6)
            if let p = VoiceTaskProgress.primary(m.tasks.all) {
                TaskControlStrip(progress: p).frame(maxWidth: 760).padding(.horizontal, 28).padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(spacing: 8) {
                VoiceStatusLine()
                Toggle("Listen on launch", isOn: Binding(get: { m.autoListen }, set: { m.setAutoListen($0) }))
                    .toggleStyle(.switch).controlSize(.mini).font(T.caption).foregroundStyle(T.muted)
            }.padding(.bottom, 12)
        }
    }
}

struct ActivityView: View {
    @EnvironmentObject var m: AppModel
    @State var selected: String?
    @State private var drafting = false
    @State private var objective = ""
    var body: some View {
        let all = m.revision >= 0 ? m.tasks.all.sorted { $0.created > $1.created } : []
        let parents = all.filter { $0.parentID == nil }
        let running = all.filter { $0.state == .running || $0.state == .verifying }.count
        PageScaffold(icon: "bolt", title: "Activity", subtitle: "Background objectives and the agents working on them. Every result is independently verified before it's reported.") {
            Button { drafting = true } label: { Label("New objective", systemImage: "plus") }
                .buttonStyle(PearlButton(prominent: true)).disabled(m.currentID.isEmpty)
        } content: {
        VStack(spacing: 0) {
        HStack(spacing: 10) {
            StatTile(value: "\(running)", label: "Working now", tint: running > 0 ? T.amber : T.pearl)
            StatTile(value: "\(all.filter { $0.state == .awaitingApproval || $0.state == .paused }.count)", label: "Waiting on you")
            StatTile(value: "\(parents.filter { $0.state == .done }.count)", label: "Verified done", tint: T.ok)
            StatTile(value: "\(parents.filter { [.failed, .unverified, .interrupted].contains($0.state) }.count)", label: "Need attention")
            Spacer()
        }.padding(.horizontal, 28).padding(.bottom, 14)
        AgentControlStrip()
        Rectangle().fill(T.hairline).frame(height: 1)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if parents.isEmpty {
                    EmptyState(icon: "sparkle", title: "No background tasks",
                               detail: "Research and multi-step work you delegate shows live progress here.")
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(parents) { t in
                            Button { withAnimation(T.pane) { selected = t.id } } label: {
                                GlassRow(selected: selected == t.id) {
                                    HStack(alignment: .top, spacing: 10) {
                                        Group { if t.state == .running { AgentActivityDot() } else { Circle().fill(stateColour(t.state.rawValue)).frame(width: 7, height: 7) } }
                                            .frame(width: 10, height: 16)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(t.objective).font(T.bodyMedium).lineLimit(2).multilineTextAlignment(.leading)
                                            HStack(spacing: 6) {
                                                StateChip(state: t.state.rawValue)
                                                Text("\(t.role) · \(t.updated.formatted(.relative(presentation: .named)))").font(T.footnote).foregroundStyle(T.muted).lineLimit(1)
                                            }
                                        }
                                    }
                                }
                            }.buttonStyle(.plain)
                        }
                    }.padding(10)
                }
            }.frame(width: 340)
            Rectangle().fill(T.hairline).frame(width: 1)
            ScrollView {
                if let id = selected, let t = m.tasks.get(id) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(t.objective).font(.system(size: 19, weight: .semibold, design: .rounded)).textSelection(.enabled)
                        HStack { StateChip(state: t.state.rawValue)
                            Text("tokens \(t.tokensIn)/\(t.tokensOut)").foregroundStyle(T.muted)
                            Spacer()
                            if ["supervisor", "universal"].contains(t.role) && t.state == .running { Button("Pause") { m.pause(t.id) }.buttonStyle(PearlButton()) }
                            if ["supervisor", "universal"].contains(t.role) && t.resumable && [.paused, .queued].contains(t.state) {
                                Button("Resume") { m.resume(t.id) }.buttonStyle(PearlButton(prominent: true))
                            }
                            if !t.state.isTerminal { Button("Cancel") { m.cancel(t.id) }.buttonStyle(PearlButton()) } }
                        if let r = t.result { Text(r).textSelection(.enabled).font(T.body).frame(maxWidth: .infinity, alignment: .leading).card(padding: 14) }
                        let kids = m.tasks.children(of: t.id)
                        SectionHeader(text: "Agents · \(kids.filter { $0.state == .running }.count) working in parallel").padding(.top, 6)
                        ForEach(kids) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    if c.state == .running { AgentActivityDot() }
                                    Text("\(c.role) — \(c.state.rawValue)").foregroundStyle(stateColour(c.state.rawValue))
                                    if !c.dependsOn.isEmpty {
                                        Text("after \(c.dependsOn.compactMap { d in kids.firstIndex { $0.id == d }.map { "#\($0 + 1)" } }.joined(separator: ", "))")
                                            .font(T.caption).foregroundStyle(T.muted)
                                    }
                                    Spacer()
                                    // Individual agent control: only this agent is affected.
                                    if [.running, .queued].contains(c.state) {
                                        Button("Pause") { m.pause(c.id) }.buttonStyle(.link).accessibilityLabel("Pause \(c.role) agent")
                                    }
                                    if c.state == .paused, !t.state.isTerminal {
                                        Button("Resume") { m.resume(c.id) }.buttonStyle(.link).accessibilityLabel("Resume \(c.role) agent")
                                    }
                                    if !c.state.isTerminal {
                                        Button("Cancel") { m.cancel(c.id) }.buttonStyle(.link).accessibilityLabel("Cancel \(c.role) agent")
                                    }
                                }
                                if let last = c.events.last(where: { ["model", "rate-limit", "isolation", "integration"].contains($0.kind) }) {
                                    Text("\(last.kind): \(last.detail)").font(T.caption).foregroundStyle(T.muted).lineLimit(2)
                                }
                                Text(c.objective).font(T.caption).foregroundStyle(T.muted)
                                if let ws = c.events.last(where: { $0.kind == "workspace" }) {
                                    Text("Workspace: \(ws.detail)").font(T.caption).foregroundStyle(T.muted)
                                }
                                if let conflict = c.events.last(where: { $0.kind == "conflict" }) {
                                    Text(conflict.detail).font(T.caption).foregroundStyle(.orange)
                                }
                                ForEach(c.artifacts, id: \.self) { a in
                                    Button(URL(fileURLWithPath: a).lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a)]) }
                                        .buttonStyle(.link)
                                }
                            }.card(padding: 12)
                        }
                        SectionHeader(text: "Timeline").padding(.top, 6)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(t.events.suffix(80).enumerated()), id: \.offset) { _, e in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(e.at.formatted(date: .omitted, time: .standard)).font(T.mono).foregroundStyle(T.muted).frame(width: 74, alignment: .leading)
                                    Text(e.kind).font(T.footnoteStrong).foregroundStyle(T.pearl.opacity(0.8)).frame(width: 84, alignment: .leading)
                                    Text(e.detail).font(T.callout).foregroundStyle(T.muted).lineLimit(3).textSelection(.enabled)
                                }.padding(.vertical, 4)
                            }
                        }.card(padding: 12)
                    }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    if parents.isEmpty {
                        EmptyState(icon: "sparkles", title: "No agent activity",
                                   detail: "Background research and cross-app tasks appear here with live progress.")
                    } else {
                        EmptyState(icon: "list.bullet.rectangle", title: "Select a task", detail: "See its steps, evidence and controls.")
                    }
                }
            }
        }
        }
        }.sheet(isPresented: $drafting) {
            VStack(alignment: .leading, spacing: 12) {
                Text("New background objective").font(T.title)
                Text("Results are sent to the current conversation. This uses your configured reasoning provider and can incur charges. New objectives use one planning call and up to four worker calls.").font(T.caption)
                TextEditor(text: $objective).frame(minHeight: 130).accessibilityLabel("Background objective")
                HStack {
                    Button("Cancel") { drafting = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Submit to provider") {
                        let text = objective.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty, text.count <= 4_000, !m.currentID.isEmpty else { return }
                        m.startAgents(objective: text, conversation: m.currentID)
                        objective = ""; drafting = false
                    }.buttonStyle(PearlButton(prominent: true))
                        .disabled(objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || objective.count > 4_000)
                }
            }.padding(22).frame(width: 490)
        }
    }
}

struct SkillsView: View {
    @EnvironmentObject var m: AppModel
    @State var skillName = ""
    @State private var skillRun: Skill?
    @State private var skillEdit: Skill?
    @State private var creatingSkill = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skills").font(T.title)
            Text("Workflows are authored explicitly and require review before approval. Thozha does not monitor global input or record other applications.").foregroundStyle(T.muted).font(T.caption)
            HStack {
                Button("Create workflow") { creatingSkill = true }.buttonStyle(PearlButton(prominent: true))
            }
            List(m.revision >= 0 ? m.skills.all : []) { s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(s.name).font(.headline); Text("v\(s.version) · \(s.status.rawValue) · \(s.verifiedRuns)/\(s.runs) verified").font(T.caption).foregroundStyle(T.muted); Spacer()
                        if s.status != .active { Button("Approve") { m.skills.approve(s.id); m.refresh() }.buttonStyle(PearlButton(prominent: true)) }
                        if s.status == .active { Button("Disable") { m.skills.disable(s.id); m.refresh() }.buttonStyle(PearlButton()) }
                        if s.status == .active {
                            Button("Run…") { skillRun = s }.buttonStyle(PearlButton())
                        }
                        Button("Review & edit…") { skillEdit = s }.buttonStyle(.link)
                        Button("Delete") { m.skills.delete(s.id); m.refresh() }.buttonStyle(.link) }
                    ForEach(Array(s.steps.enumerated()), id: \.offset) { i, st in
                        Text("\(i + 1). \(st.action) \(st.target)\(st.text.map { " “\($0)”" } ?? "")").font(T.mono).foregroundStyle(T.muted)
                    }
                }
            }.scrollContentBackground(.hidden)
        }.padding(20)
            .sheet(isPresented: $creatingSkill) { ManualSkillSheet { skill in m.refresh(); skillName = skill.name } }
            .sheet(item: $skillRun) { SkillRunSheet(skill: $0) }
            .sheet(item: $skillEdit) { SkillEditSheet(skill: $0) }
    }
}

private struct ManualSkillSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var app = ""
    @State private var rows = "press | Save\ntype | Message | {text1}"
    @State private var error: String?
    let onCreated: (Skill) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Create workflow").font(T.title)
            Text("Enter one action per line as action | target | optional text. Use {text1}, {text2}, etc. for values requested at run time.")
                .font(T.caption).foregroundStyle(T.muted)
            TextField("Workflow name", text: $name)
            TextField("Application name", text: $app)
            TextEditor(text: $rows).font(T.monoBody).frame(minHeight: 180)
            if let error { Text(error).font(T.caption).foregroundStyle(T.danger) }
            HStack {
                Button("Cancel") { dismiss() }.buttonStyle(PearlButton())
                Spacer()
                Button("Save for review") { save() }.buttonStyle(PearlButton(prominent: true))
            }
        }.padding(20).frame(width: 560)
    }

    private func save() {
        let lines = rows.split(whereSeparator: \.isNewline)
        let steps = lines.compactMap { row -> PlanStep? in
            let pieces = row.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.count >= 2 else { return nil }
            return PlanStep(action: pieces[0], target: pieces[1], text: pieces.count == 3 && !pieces[2].isEmpty ? pieces[2] : nil)
        }
        guard steps.count == lines.count else { error = "Each non-empty row needs action | target."; return }
        do {
            let skill = try model.skills.createDraft(name: name, app: app, steps: steps)
            onCreated(skill); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct LicenseView: View {
    @EnvironmentObject var m: AppModel
    @State var token = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("License").font(T.title)
            Text("SANDBOX — no payments are processed. Licenses are verified offline with Ed25519.").font(T.caption).foregroundStyle(T.amber)
            switch m.license {
            case .valid(let e): Text("Active: \(e.plan.rawValue)\(e.expires.map { " until \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "")")
            case .expired(let e): Text("Expired \(e.expires?.formatted() ?? "")").foregroundStyle(T.danger)
            case .invalidSignature: Text("Signature invalid").foregroundStyle(T.danger)
            case .malformed: Text("Not a Thozha license").foregroundStyle(T.danger)
            case .noLicense: Text("No license").foregroundStyle(T.muted)
            }
            TextEditor(text: $token).font(T.mono).frame(height: 90).scrollContentBackground(.hidden).background(T.graphite)
            Button("Activate") { m.activate(token) }.buttonStyle(PearlButton(prominent: true))
            if let error = m.licenseActivationError { Text(error).font(T.caption).foregroundStyle(T.danger) }
            Spacer()
        }.padding(20)
    }
}

struct RoutinesPanel: View {
    @EnvironmentObject var m: AppModel
    @State var kind: Routine.Kind = .lowDisk
    @State var value = "10"; @State var text = ""
    @State private var quietStart = "22:00"
    @State private var quietEnd = "07:00"
    @State private var error: String?
    private func time(_ minute: Int) -> String { String(format: "%02d:%02d", minute / 60, minute % 60) }
    var body: some View {
        let d = m.revision >= 0 ? m.routines.snapshot : RoutineStore.Doc()
        VStack(alignment: .leading, spacing: 12) {
            Text("Routines").font(T.title)
            Text("Routines issue notifications while Thozha is running. They do not perform actions or make up missed reminders. Manage autonomous objectives in Activity.").font(T.caption).foregroundStyle(T.muted)
            HStack {
                Picker("Routine", selection: $kind) { ForEach(Routine.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                if [.scheduledMessage, .lowDisk, .unfinishedReminder].contains(kind) {
                    TextField(kind == .scheduledMessage ? "HH:MM" : kind == .lowDisk ? "GB" : "hours", text: $value).frame(width: 70).textFieldStyle(.roundedBorder)
                }
                if kind == .scheduledMessage || kind == .appCrashed { TextField(kind == .appCrashed ? "App name" : "Reminder text", text: $text).textFieldStyle(.roundedBorder) }
                Button("Add") {
                    let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let threshold: Double
                    switch kind {
                    case .scheduledMessage:
                        guard let minute = RoutineStore.minuteOfDay(value), !label.isEmpty else { error = "Enter a valid time and reminder text."; return }
                        threshold = Double(minute)
                    case .lowDisk, .unfinishedReminder:
                        guard let n = Double(value), n.isFinite, n > 0, n <= 1_000_000 else { error = "Enter a positive threshold."; return }
                        threshold = n
                    case .appCrashed:
                        guard !label.isEmpty else { error = "Enter the watched application name."; return }
                        threshold = 0
                    case .taskFinished: threshold = 0
                    }
                    m.routines.add(kind, name: kind.rawValue, threshold: threshold, text: [.scheduledMessage, .appCrashed].contains(kind) ? label : "")
                    error = nil; m.refresh()
                }.buttonStyle(PearlButton(prominent: true))
            }
            Toggle("Pause all routines", isOn: Binding(get: { d.paused }, set: { m.routines.setPaused($0); m.refresh() }))
            if let start = d.quietStart, let end = d.quietEnd { Text("Quiet hours: \(time(start))–\(time(end)) local time") }
            HStack {
                TextField("Quiet start", text: $quietStart).frame(width: 95)
                TextField("Quiet end", text: $quietEnd).frame(width: 95)
                Button("Set quiet hours") {
                    guard let start = RoutineStore.minuteOfDay(quietStart), let end = RoutineStore.minuteOfDay(quietEnd), start != end else { error = "Enter two different times in HH:MM format."; return }
                    m.routines.setQuietHours(start: start, end: end); error = nil; m.refresh()
                }
                Button("Clear quiet hours") { m.routines.setQuietHours(start: nil, end: nil); error = nil; m.refresh() }
            }.textFieldStyle(.roundedBorder)
            if let error { Text(error).foregroundStyle(T.danger) }
            ForEach(d.routines) { r in
                HStack {
                    Toggle(isOn: Binding(get: { r.enabled }, set: { m.routines.setEnabled(r.id, $0); m.refresh() })) {
                        Text("\(r.kind.rawValue) · \(r.threshold.formatted())\(r.text.isEmpty ? "" : " · \(r.text)")\(r.lastFired.map { " · last \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
                    }
                    Button("Remove") { m.routines.remove(r.id); m.refresh() }.buttonStyle(.link)
                }.font(T.caption)
            }
            if !d.history.isEmpty { Text("History: " + d.history.suffix(3).map(\.message).joined(separator: " · ")).font(T.caption).foregroundStyle(T.muted) }
        }
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject var m: AppModel
    @State private var traceExportStatus: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Diagnostics").font(T.title)
            Group {
                Text("Data folder: \(m.paths.root.path)")
                Text("Accessibility: \(AXEnvironment.trusted ? "granted" : "not granted")")
                Text("OpenAI key: \(m.hasOpenAIKey ? "configured" : "missing")")
                Text("Conversations: \(m.conversations.all.count) · tasks: \(m.tasks.all.count) · memory: \(m.memory.all.count) · skills: \(m.skills.all.count)")
                Text("Recovered at launch: \(m.recovered.requeued.count) requeued, \(m.recovered.interrupted.count) interrupted")
                Text("Gemini key: \(m.hasGeminiKey ? "configured" : "missing") · voice: \(m.voiceStatus)")
            }.font(T.monoBody).foregroundStyle(T.muted)
            if let failure = m.tasks.persistenceFailure {
                Text(failure).font(T.caption).foregroundStyle(T.danger)
                Button("Retry saving tasks") { _ = m.tasks.retryPersistence(); m.refresh() }
                Text("If the original task file could not be read, it remains protected and cannot be replaced by this retry.")
                    .font(T.caption).foregroundStyle(T.muted)
            }
            SectionHeader(text: "Execution diagnostics (local, bounded, no screen capture)")
            Picker("Trace level", selection: Binding(get: { m.config.executionTraceLevel ?? .basic },
                                                       set: { value in m.configure { $0.executionTraceLevel = value } })) {
                Text("Off").tag(ExecutionTraceLevel.off)
                Text("Basic metadata").tag(ExecutionTraceLevel.basic)
                Text("Detailed stages").tag(ExecutionTraceLevel.detailed)
            }.frame(width: 260)
            Toggle("Capture original instructions and detailed action text", isOn: Binding(
                get: { m.config.captureDiagnosticContent ?? false },
                set: { value in m.configure { $0.captureDiagnosticContent = value } }
            ))
            Text("Off by default. When enabled, redacted task text and action details may be stored in the local trace log. Sanitized exports omit instructions, targets, window names and event text. No audio, screenshots or keys are stored.")
                .font(T.caption).foregroundStyle(T.muted)
            if let failure = m.executionTraces.persistenceFailure {
                Text("Execution trace storage: \(failure)").font(T.caption).foregroundStyle(T.danger)
            }
            HStack {
                Button("Export sanitized traces…") { exportTraces() }.buttonStyle(PearlButton())
                Button("Clear traces") { m.executionTraces.removeAll(); m.refresh() }.buttonStyle(PearlButton())
                if let traceExportStatus { Text(traceExportStatus).font(T.caption).foregroundStyle(T.muted) }
            }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let _ = m.revision
                let traces = Array(m.executionTraces.all.sorted { $0.startedAt > $1.startedAt }.prefix(12))
                if traces.isEmpty {
                    Text("No execution traces yet.").font(T.caption).foregroundStyle(T.muted)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(traces) { trace in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(trace.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(trace.capability) · \(trace.outcome ?? "running") · \(trace.durationMs.map { "\($0) ms" } ?? "—")")
                                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                                Text("\(trace.provider ?? "—") / \(trace.model ?? "—") · \(trace.targetApplication ?? "target not resolved") · \(trace.targetBundleID ?? "bundle ID unknown") · \(trace.instructionLength) input bytes")
                                    .font(T.mono).foregroundStyle(T.muted)
                                Text(trace.events.suffix(8).map { event in
                                    "\(event.stage): \(event.outcome)\(event.failureCategory.map { " [\($0)]" } ?? "")\(event.durationMs.map { " (\($0) ms)" } ?? "")"
                                }.joined(separator: "  →  "))
                                    .font(T.mono).foregroundStyle(T.muted)
                            }
                            .padding(8).background(T.graphite2, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            SectionHeader(text: "Voice pipeline (live counters, no audio stored)")
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let s = m.voice.snapshot()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Mic").frame(width: 40, alignment: .leading)
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(T.wash(0.08))
                                Capsule().fill(m.voice.micLevel >= m.voice.gateLevel ? T.amber : T.muted)
                                    .frame(width: g.size.width * CGFloat(min(1, sqrt(Double(m.voice.micLevel)) * 3)))
                                Rectangle().fill(T.wash(0.6)).frame(width: 1)
                                    .offset(x: g.size.width * CGFloat(min(1, sqrt(Double(m.voice.gateLevel)) * 3)))
                            }
                        }.frame(height: 6)
                    }
                    let wire = m.live?.transportStats
                    Text("Gemini Live · \(m.live?.config.model ?? m.config.liveModel) · \(m.live?.config.voice ?? m.config.voice) · \(m.voiceStatus)")
                    Text("Mic \(m.voice.capturing ? "on" : "off") · \(s.inChannels) ch @ \(Int(s.inRate)) Hz · \(s.buffers) captured · \(s.gatedChunks) attenuated · PCM16 mono 16 kHz · RMS \(String(format: "%.4f", s.lastSentRMS))")
                    Text("WebSocket: \(wire?.writtenChunks ?? 0) writes completed (\(wire?.writtenBytes ?? 0) B) · \(wire?.droppedChunks ?? 0) skipped · \(wire?.sendFailures ?? 0) failed · \(m.voiceRecoveries) retries")
                    if let last = m.lastTransport {
                        Text("Last closed connection: \(last.droppedChunks) audio chunks / \(last.droppedBytes) B dropped or locally unconfirmed. A completed write does not prove provider receipt.")
                    }
                    Text("Native PCM24 kHz: \(wire?.nativeAudioBytes ?? 0) B received · \(s.playedBuffers) buffers played · \(m.voice.isSpeaking ? "playing" : "idle") · first audio after first input transcript: \(m.firstNativeAudioMS.map { "\($0) ms" } ?? "—") · measured \(m.voiceLatency.summary)\(FramePacingMonitor.summaries.isEmpty ? "" : " · frames " + FramePacingMonitor.summaries.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; "))")
                }
            }.font(T.monoBody).foregroundStyle(T.muted)
            SectionHeader(text: "Provider health (this session)")
            let health = m.revision >= 0 ? ProviderHealth.shared.all : [:]
            if health.isEmpty { Text("No provider calls yet.").font(T.caption).foregroundStyle(T.muted) }
            ForEach(health.keys.sorted(), id: \.self) { k in
                let s = health[k]!
                Text("\(k): \(s.calls) calls · \(s.successes) ok · \(s.rateLimited) rate-limited · \(s.serverErrors) server errors · \(s.retries) retries · last \(s.lastStatus) in \(s.lastLatencyMs) ms\(ProviderHealth.shared.blockedUntil(k) != nil ? " · PAUSED (cooling down)" : "")")
                    .font(T.monoBody).foregroundStyle(T.muted)
            }
            Spacer()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func exportTraces() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "thozha-execution-traces.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try m.executionTraces.sanitizedExport().write(to: url, options: .atomic)
            traceExportStatus = "Sanitized export saved."
        } catch {
            traceExportStatus = "Export failed: \(Redactor.redact(String(describing: error)))"
        }
    }
}


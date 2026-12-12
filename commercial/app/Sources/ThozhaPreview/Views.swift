import SwiftUI
import ThozhaCore
import ThozhaAX

enum Pane: String, CaseIterable, Identifiable {
    case chat = "Conversations", activity = "Activity", skills = "Skills", memory = "Memory",
         settings = "Settings", license = "License", diagnostics = "Diagnostics"
    var id: String { rawValue }
    var icon: String {
        switch self { case .chat: "bubble.left"; case .activity: "bolt"; case .skills: "wand.and.stars"
        case .memory: "brain"; case .settings: "gearshape"; case .license: "key"; case .diagnostics: "stethoscope" }
    }
}

struct Workspace: View {
    @EnvironmentObject var m: AppModel
    @State var pane: Pane = .chat
    var body: some View {
        Group {
            if !m.onboarded { Onboarding() } else {
                HStack(spacing: 0) {
                    Sidebar(pane: $pane).frame(width: 220)
                    Rectangle().fill(T.hairline).frame(width: 1)
                    Group {
                        switch pane {
                        case .chat: ChatView()
                        case .activity: ActivityView()
                        case .skills: SkillsView()
                        case .memory: MemoryView()
                        case .settings: SettingsView()
                        case .license: LicenseView()
                        case .diagnostics: DiagnosticsView()
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(T.black).foregroundStyle(T.pearl).preferredColorScheme(.dark)
        .frame(minWidth: 860, minHeight: 560)
    }
}

struct Sidebar: View {
    @EnvironmentObject var m: AppModel
    @Binding var pane: Pane
    @State var query = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Thozha").font(.system(size: 15, weight: .semibold)).padding(.top, 14)
            ForEach(Pane.allCases) { p in
                Button { pane = p } label: {
                    Label(p.rawValue, systemImage: p.icon).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5).padding(.horizontal, 8)
                        .background(pane == p ? T.graphite2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).font(T.body)
            }
            if pane == .chat {
                HStack { SectionHeader(text: "Chats"); Spacer()
                    Button { m.newConversation() } label: { Image(systemName: "plus") }.buttonStyle(.plain) }
                    .padding(.top, 8)
                TextField("Search", text: $query).textFieldStyle(.plain).padding(6)
                    .background(T.graphite, in: RoundedRectangle(cornerRadius: 6))
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(m.revision >= 0 ? m.conversations.search(query).filter { !$0.archived } : []) { c in
                            Button { m.select(c.id) } label: {
                                Text(c.title).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 5).padding(.horizontal, 8)
                                    .background(c.id == m.currentID ? T.graphite2 : .clear, in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain).font(T.body)
                            .contextMenu {
                                Button("Archive") { m.conversations.setArchived(c.id, true); m.currentID = m.conversations.currentOrFirst().id; m.refresh() }
                                Button("Delete", role: .destructive) { m.conversations.delete(c.id); m.currentID = m.conversations.currentOrFirst().id; m.refresh() }
                            }
                        }
                    }
                }
            }
            Spacer()
        }.padding(.horizontal, 12).background(T.graphite)
    }
}

struct ChatView: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(m.current?.messages ?? []) { msg in
                            HStack {
                                if msg.role == .user { Spacer(minLength: 80) }
                                Text(msg.text).textSelection(.enabled).font(T.body)
                                    .padding(10)
                                    .background(msg.role == .user ? T.graphite2 : (msg.role == .task ? T.amber.opacity(0.12) : .clear),
                                                in: RoundedRectangle(cornerRadius: T.radius))
                                    .foregroundStyle(msg.role == .system ? T.muted : T.pearl)
                                if msg.role != .user { Spacer(minLength: 80) }
                            }.id(msg.id)
                        }
                    }.padding(20)
                }.onChange(of: m.current?.messages.count) { _, _ in
                    if let last = m.current?.messages.last { withAnimation(T.spring) { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            if m.current?.messages.isEmpty ?? true {
                VStack(spacing: 6) {
                    Text("What can I do for you?").font(.system(size: 22, weight: .semibold))
                    Text("Ask anything, tell me to do something in an app, or ask me to show you how.").foregroundStyle(T.muted).font(T.body)
                }.frame(maxHeight: .infinity)
            }
            HStack(spacing: 10) {
                TextField(m.hasAnyKey || m.config.primary != nil ? "Message \(m.assistantName)" : "Connect an engine in Settings to start", text: $m.draft, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain).font(.system(size: 14)).onSubmit { m.send() }
                if m.busy { ProgressView().controlSize(.small) }
                Button { m.send() } label: { Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold)).frame(width: 26, height: 26)
                    .background(m.draft.isEmpty ? T.graphite2 : T.pearl, in: Circle()).foregroundStyle(m.draft.isEmpty ? T.muted : T.black) }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: []).disabled(m.draft.isEmpty || m.busy).accessibilityLabel("Send")
                Button { m.toggleVoice() } label: {
                    Image(systemName: m.voiceOn ? "waveform" : "mic").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(m.voiceOn ? T.black : T.pearl).frame(width: 30, height: 30)
                        .background(m.voiceOn ? T.pearl : T.graphite2, in: Circle())
                }.buttonStyle(.plain).help(m.voiceStatus)
            }.padding(.horizontal, 14).padding(.vertical, 10)
            .background(T.graphite, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(T.hairline))
            .padding(.horizontal, 20).padding(.bottom, 6)
            Text(m.voiceOn ? m.voiceStatus : " ").font(T.caption).foregroundStyle(T.muted).padding(.bottom, 10)
        }
    }
}

struct ActivityView: View {
    @EnvironmentObject var m: AppModel
    @State var selected: String?
    var body: some View {
        let all = m.revision >= 0 ? m.tasks.all.sorted { $0.created > $1.created } : []
        let parents = all.filter { $0.parentID == nil }
        HStack(spacing: 0) {
            List(parents, selection: $selected) { t in
                VStack(alignment: .leading, spacing: 3) {
                    HStack { Circle().fill(stateColour(t.state.rawValue)).frame(width: 7, height: 7)
                        Text(t.objective).lineLimit(1) }
                    Text("\(t.role) · \(t.state.rawValue) · \(m.conversations.get(t.conversationID)?.title ?? "chat")")
                        .font(T.caption).foregroundStyle(T.muted).lineLimit(1)
                }.tag(t.id)
            }.scrollContentBackground(.hidden).frame(width: 320)
            Rectangle().fill(T.hairline).frame(width: 1)
            ScrollView {
                if let id = selected, let t = m.tasks.get(id) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(t.objective).font(T.title)
                        HStack { Text(t.state.rawValue).foregroundStyle(stateColour(t.state.rawValue))
                            Text("tokens \(t.tokensIn)/\(t.tokensOut)").foregroundStyle(T.muted)
                            Spacer()
                            if t.role == "supervisor" && t.state == .running { Button("Pause") { m.pause(t.id) }.buttonStyle(PearlButton()) }
                            if t.state == .paused { Button("Resume") { m.resume(t.id) }.buttonStyle(PearlButton(prominent: true)) }
                            if !t.state.isTerminal { Button("Cancel") { m.cancel(t.id) }.buttonStyle(PearlButton()) } }
                        if let r = t.result { Text(r).textSelection(.enabled).font(T.body) }
                        SectionHeader(text: "Agents")
                        ForEach(m.tasks.children(of: t.id)) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(c.role) — \(c.state.rawValue)").foregroundStyle(stateColour(c.state.rawValue))
                                Text(c.objective).font(T.caption).foregroundStyle(T.muted)
                                ForEach(c.artifacts, id: \.self) { a in
                                    Button(URL(fileURLWithPath: a).lastPathComponent) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a)]) }
                                        .buttonStyle(.link)
                                }
                            }
                        }
                        SectionHeader(text: "Events")
                        ForEach(Array(t.events.enumerated()), id: \.offset) { _, e in
                            Text("\(e.at.formatted(date: .omitted, time: .standard))  \(e.kind)  \(e.detail)").font(.system(size: 11, design: .monospaced)).foregroundStyle(T.muted)
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(parents.isEmpty ? "No tasks yet." : "Select a task.").foregroundStyle(T.muted).padding(40)
                }
            }
        }
    }
}

struct MemoryView: View {
    @EnvironmentObject var m: AppModel
    @State var newText = ""; @State var kind: MemoryItem.Kind = .instruction
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Memory & instructions").font(T.title)
            Text("Shared across all conversations. Instructions never grant permissions.").foregroundStyle(T.muted).font(T.caption)
            HStack {
                Picker("", selection: $kind) { Text("Instruction").tag(MemoryItem.Kind.instruction); Text("Preference").tag(MemoryItem.Kind.preference); Text("Fact").tag(MemoryItem.Kind.fact) }.frame(width: 130)
                TextField("Add…", text: $newText).textFieldStyle(.roundedBorder)
                Button("Add") { if !newText.isEmpty { m.memory.remember(newText, kind: kind); newText = ""; m.refresh() } }.buttonStyle(PearlButton(prominent: true))
            }
            List(m.revision >= 0 ? m.memory.all : []) { item in
                VStack(alignment: .leading, spacing: 2) {
                    HStack { Text(item.kind.rawValue.uppercased()).font(T.caption).foregroundStyle(T.amber)
                        Text(item.text).strikethrough(item.revoked); Spacer()
                        if !item.revoked { Button("Revoke") { m.memory.revoke(item.id); m.refresh() }.buttonStyle(.link) }
                        Button("Forget") { m.memory.forget(item.id); m.refresh() }.buttonStyle(.link) }
                    if !item.history.isEmpty { Text("\(item.history.count) earlier version(s)").font(T.caption).foregroundStyle(T.muted) }
                }
            }.scrollContentBackground(.hidden)
        }.padding(20)
    }
}

struct SkillsView: View {
    @EnvironmentObject var m: AppModel
    @State var skillName = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skills").font(T.title)
            Text("Learned workflows run only after you review and approve them. Recording captures control names and menu choices — never typed characters, passwords, coordinates or screenshots.").foregroundStyle(T.muted).font(T.caption)
            HStack {
                TextField("Skill name (say it later to run it)", text: $skillName).textFieldStyle(.roundedBorder).frame(width: 280)
                if m.teaching {
                    Button("Stop & review") { m.stopTeaching(name: skillName); skillName = "" }.buttonStyle(PearlButton(prominent: true))
                    Circle().fill(T.danger).frame(width: 8, height: 8); Text("Watching…").font(T.caption).foregroundStyle(T.danger)
                } else {
                    Button("Watch me") { m.startTeaching() }.buttonStyle(PearlButton(prominent: true)).disabled(!AXEnvironment.trusted)
                }
            }
            List(m.revision >= 0 ? m.skills.all : []) { s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(s.name).font(.headline); Text("v\(s.version) · \(s.status.rawValue) · \(s.verifiedRuns)/\(s.runs) verified").font(T.caption).foregroundStyle(T.muted); Spacer()
                        if s.status != .active { Button("Approve") { m.skills.approve(s.id); m.refresh() }.buttonStyle(PearlButton(prominent: true)) }
                        if s.status == .active { Button("Disable") { m.skills.disable(s.id); m.refresh() }.buttonStyle(PearlButton()) }
                        if s.status == .active && s.parameters.isEmpty { Button("Run") { m.runSkill(s, conversation: m.currentID) }.buttonStyle(PearlButton()) }
                        if !s.parameters.isEmpty { Text("say “\(s.name): …”").font(T.caption).foregroundStyle(T.muted) }
                        Button("Delete") { m.skills.delete(s.id); m.refresh() }.buttonStyle(.link) }
                    ForEach(Array(s.steps.enumerated()), id: \.offset) { i, st in
                        Text("\(i + 1). \(st.action) \(st.target)\(st.text.map { " “\($0)”" } ?? "")").font(.system(size: 11, design: .monospaced)).foregroundStyle(T.muted)
                    }
                }
            }.scrollContentBackground(.hidden)
        }.padding(20)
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
            TextEditor(text: $token).font(.system(size: 11, design: .monospaced)).frame(height: 90).scrollContentBackground(.hidden).background(T.graphite)
            Button("Activate") { m.activate(token) }.buttonStyle(PearlButton(prominent: true))
            Spacer()
        }.padding(20)
    }
}

struct RoutinesPanel: View {
    @EnvironmentObject var m: AppModel
    @State var kind: Routine.Kind = .lowDisk
    @State var value = "10"; @State var text = ""
    var body: some View {
        let d = m.revision >= 0 ? m.routines.snapshot : RoutineStore.Doc()
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("", selection: $kind) { ForEach(Routine.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.frame(width: 170)
                TextField(kind == .scheduledMessage ? "HH:MM" : kind == .lowDisk ? "GB" : "hours", text: $value).frame(width: 70).textFieldStyle(.roundedBorder)
                if kind == .scheduledMessage || kind == .appCrashed { TextField(kind == .appCrashed ? "App name" : "Reminder text", text: $text).textFieldStyle(.roundedBorder) }
                Button("Add") {
                    let th: Double = kind == .scheduledMessage
                        ? Double(value.split(separator: ":").compactMap { Int($0) }.enumerated().reduce(0) { $0 + ($1.offset == 0 ? $1.element * 60 : $1.element) })
                        : Double(value) ?? 0
                    m.routines.add(kind, name: kind.rawValue, threshold: th, text: text); m.refresh()
                }.buttonStyle(PearlButton(prominent: true))
                Toggle("Pause all", isOn: Binding(get: { d.paused }, set: { m.routines.setPaused($0); m.refresh() }))
            }
            ForEach(d.routines) { r in
                HStack {
                    Toggle(isOn: Binding(get: { r.enabled }, set: { m.routines.setEnabled(r.id, $0); m.refresh() })) {
                        Text("\(r.kind.rawValue) · \(Int(r.threshold))\(r.text.isEmpty ? "" : " · \(r.text)")\(r.lastFired.map { " · last \($0.formatted(date: .omitted, time: .shortened))" } ?? "")")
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
            }.font(.system(size: 12, design: .monospaced)).foregroundStyle(T.muted)
            SectionHeader(text: "Provider health (this session)")
            let health = m.revision >= 0 ? ProviderHealth.shared.all : [:]
            if health.isEmpty { Text("No provider calls yet.").font(T.caption).foregroundStyle(T.muted) }
            ForEach(health.keys.sorted(), id: \.self) { k in
                let s = health[k]!
                Text("\(k): \(s.calls) calls · \(s.successes) ok · \(s.rateLimited) rate-limited · \(s.serverErrors) server errors · \(s.retries) retries · last \(s.lastStatus) in \(s.lastLatencyMs) ms\(ProviderHealth.shared.blockedUntil(k) != nil ? " · PAUSED (cooling down)" : "")")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(T.muted)
            }
            SectionHeader(text: "Routines (notify only — never act)")
            RoutinesPanel()
            Spacer()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}


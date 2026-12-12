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
            HStack {
                TextField(m.hasOpenAIKey ? "Message Thozha   (do: … for computer actions, agent: … for background work)" : "Add an OpenAI key in Settings to chat", text: $m.draft)
                    .textFieldStyle(.plain).onSubmit { m.send() }
                if m.busy { ProgressView().controlSize(.small) }
            }.padding(12).background(T.graphite, in: RoundedRectangle(cornerRadius: T.radius)).padding(16)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Skills").font(T.title)
            Text("Learned workflows run only after you review and approve them.").foregroundStyle(T.muted).font(T.caption)
            List(m.revision >= 0 ? m.skills.all : []) { s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(s.name).font(.headline); Text("v\(s.version) · \(s.status.rawValue) · \(s.verifiedRuns)/\(s.runs) verified").font(T.caption).foregroundStyle(T.muted); Spacer()
                        if s.status != .active { Button("Approve") { m.skills.approve(s.id); m.refresh() }.buttonStyle(PearlButton(prominent: true)) }
                        if s.status == .active { Button("Disable") { m.skills.disable(s.id); m.refresh() }.buttonStyle(PearlButton()) }
                        Button("Delete") { m.skills.delete(s.id); m.refresh() }.buttonStyle(.link) }
                    ForEach(Array(s.steps.enumerated()), id: \.offset) { i, st in
                        Text("\(i + 1). \(st.action) \(st.target)\(st.text.map { " “\($0)”" } ?? "")").font(.system(size: 11, design: .monospaced)).foregroundStyle(T.muted)
                    }
                }
            }.scrollContentBackground(.hidden)
        }.padding(20)
    }
}

struct SettingsView: View {
    @EnvironmentObject var m: AppModel
    @State var key = ""; @State var status = ""; @State var limit = 10.0
    var body: some View {
        Form {
            Section("OpenAI (your own API key, stored in the Keychain)") {
                SecureField("sk-…", text: $key)
                HStack {
                    Button("Validate & save") {
                        let k = key; status = "Checking…"
                        Task { if let err = await validateOpenAIKey(k) { status = err } else { try? m.secrets.set(k, for: "openai"); key = ""; status = "Saved"; m.refresh() } }
                    }
                    Button("Delete key", role: .destructive) { m.secrets.delete("openai"); status = "Deleted"; m.refresh() }
                    Text(m.hasOpenAIKey ? "Configured" : "Not configured").foregroundStyle(T.muted)
                    Text(status).foregroundStyle(T.amber)
                }
            }
            Section("Usage this month (estimate)") {
                let u = m.ledger.current()
                Text("\(u.calls) calls · \(u.tokensIn) in / \(u.tokensOut) out tokens · ≈ $\(String(format: "%.3f", m.ledger.estimatedUSD()))")
                Stepper("Spending limit: $\(Int(limit))", value: $limit, in: 1...200).onChange(of: limit) { _, v in m.ledger.limitUSD = v }
            }
            Section("Voice") {
                Text("Voice conversation is not yet available in the Preview. Wake word “Hey Thozha” requires a commercially licensed model (release blocker).").foregroundStyle(T.muted)
            }
        }.formStyle(.grouped).padding(12).onAppear { limit = m.ledger.limitUSD }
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
            }.font(.system(size: 12, design: .monospaced)).foregroundStyle(T.muted)
            Spacer()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Onboarding: View {
    @EnvironmentObject var m: AppModel
    @State var step = 0
    @State var key = ""; @State var status = ""
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Group {
                switch step {
                case 0:
                    Text("Welcome to Thozha").font(.system(size: 30, weight: .semibold))
                    Text("A personal assistant for your Mac. This is a preview build.").foregroundStyle(T.muted)
                case 1:
                    Text("Connect OpenAI").font(T.title)
                    Text("Thozha uses your own API key. It is stored only in your Keychain.").foregroundStyle(T.muted)
                    SecureField("sk-…", text: $key).frame(width: 360)
                    Button("Validate") { let k = key; status = "Checking…"
                        Task { if let e = await validateOpenAIKey(k) { status = e } else { try? m.secrets.set(k, for: "openai"); status = "Saved"; key = "" } } }
                    Text(status).foregroundStyle(T.amber)
                case 2:
                    Text("Accessibility").font(T.title)
                    Text("Needed only for “do it for me” actions. Thozha reads control names, not your screen pixels.").foregroundStyle(T.muted).multilineTextAlignment(.center)
                    Text(AXEnvironment.trusted ? "Granted" : "Not granted").foregroundStyle(AXEnvironment.trusted ? T.ok : T.muted)
                    Button("Open Accessibility settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                default:
                    Text("Privacy").font(T.title)
                    Text("No screen recording. No analytics. Data stays in ~/Library/Application Support/Thozha Preview.").foregroundStyle(T.muted).multilineTextAlignment(.center)
                }
            }.frame(maxWidth: 480)
            HStack {
                if step > 0 { Button("Back") { withAnimation(T.spring) { step -= 1 } }.buttonStyle(PearlButton()) }
                Button(step < 3 ? (step == 1 ? "Skip / Continue" : "Continue") : "Open Thozha") {
                    withAnimation(T.spring) { if step < 3 { step += 1 } else { m.finishOnboarding() } }
                }.buttonStyle(PearlButton(prominent: true))
            }
            Spacer()
        }.frame(maxWidth: .infinity)
    }
}

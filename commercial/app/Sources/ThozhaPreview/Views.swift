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
                TextField(m.hasAnyKey ? "Message \(m.assistantName)" : "Add an API key in Settings to start", text: $m.draft, axis: .vertical)
                    .lineLimit(1...5).textFieldStyle(.plain).font(.system(size: 14)).onSubmit { m.send() }
                if m.busy { ProgressView().controlSize(.small) }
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
    @State var gkey = ""; @State var gstatus = ""; @State var name = ""; @State var voiceName = "Puck"
    @State var psize = 1.0; @State var pglow = 0.6; @State var pspeed = 1.0
    @State var ptrail = true; @State var ppanel = true; @State var preduce = false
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
            Section("Google Gemini (voice conversation; also usable for reasoning)") {
                SecureField("Gemini API key", text: $gkey)
                HStack {
                    Button("Validate & save") {
                        let k = gkey; gstatus = "Checking…"
                        Task { if let err = await validateGeminiKey(k) { gstatus = err } else { try? m.secrets.set(k, for: "gemini"); gkey = ""; gstatus = "Saved"; m.refresh() } }
                    }
                    Button("Delete key", role: .destructive) { m.secrets.delete("gemini"); gstatus = "Deleted"; m.refresh() }
                    Text(m.hasGeminiKey ? "Configured" : "Not configured").foregroundStyle(T.muted)
                    Text(gstatus).foregroundStyle(T.amber)
                }
            }
            Section("Assistant") {
                TextField("Name", text: $name).onSubmit { UserDefaults.standard.set(name.isEmpty ? "Thozha" : name, forKey: "assistantName"); m.refresh() }
                Picker("Voice", selection: $voiceName) {
                    ForEach(["Puck", "Charon", "Fenrir", "Orus", "Kore", "Aoede", "Leda", "Zephyr"], id: \.self) { Text($0) }
                }.onChange(of: voiceName) { _, v in UserDefaults.standard.set(v, forKey: "voiceName") }
                HStack { Text("Microphone"); LevelBar(level: m.micLevel) ; Text("Playback"); LevelBar(level: m.playLevel) }
                Text("Echo cancellation and noise suppression use macOS voice processing. Wake word “Hey Thozha” is not yet available (no commercially licensed model) — use the mic button.").font(T.caption).foregroundStyle(T.muted)
            }
            Section("Thozha Pointer") {
                Text(PointerBridge.shared.available ? "Overlay bundled" : "Overlay not bundled in this build").foregroundStyle(T.muted)
                Slider(value: $psize, in: 0.6...2) { Text("Size") }.onChange(of: psize) { _, v in PointerBridge.shared.configure(["size": v]) }
                Slider(value: $pglow, in: 0...1) { Text("Glow") }.onChange(of: pglow) { _, v in PointerBridge.shared.configure(["glow": v]) }
                Slider(value: $pspeed, in: 0.3...3) { Text("Speed") }.onChange(of: pspeed) { _, v in PointerBridge.shared.configure(["speed": v]) }
                Toggle("Trail", isOn: $ptrail).onChange(of: ptrail) { _, v in PointerBridge.shared.configure(["trail": v]) }
                Toggle("Instruction panel", isOn: $ppanel).onChange(of: ppanel) { _, v in PointerBridge.shared.configure(["panel": v]) }
                Toggle("Reduce motion", isOn: $preduce).onChange(of: preduce) { _, v in PointerBridge.shared.configure(["reduce_motion": v]) }
            }
            Section("Permissions") {
                HStack { Text("Accessibility"); Spacer(); Text(AXEnvironment.trusted ? "Granted" : "Not granted").foregroundStyle(AXEnvironment.trusted ? T.ok : T.danger)
                    Button("Open…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) } }
            }
        }.formStyle(.grouped).padding(12).onAppear { limit = m.ledger.limitUSD; name = m.assistantName
            voiceName = UserDefaults.standard.string(forKey: "voiceName") ?? "Puck" }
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

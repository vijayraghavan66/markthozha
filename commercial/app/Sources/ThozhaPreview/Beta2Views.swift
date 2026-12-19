import SwiftUI
import AppKit
import ThozhaCore
import ThozhaAX

/// Settings › Intelligence mode: Cloud / Hybrid / Offline, local runtime status and strategy memory.
struct IntelligenceModePanel: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var rt = Beta2Runtime.shared
    var body: some View {
        Heading(kicker: "INTELLIGENCE", title: "Operating mode", sub: m.operatingMode.limitation)
        Picker("Mode", selection: Binding(get: { m.operatingMode }, set: { m.setOperatingMode($0) })) {
            ForEach(OperatingMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }.pickerStyle(.segmented).frame(width: 360)
        GlassCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Local runtime").font(T.body)
                Text(rt.localStatus?.detail ?? (LocalRuntimePolicy.shouldAutoProbe(mode: m.operatingMode) ? "Checking…" : LocalRuntimePolicy.cloudModeDetail)).font(T.caption).foregroundStyle(T.muted)
                if let s = rt.localStatus, s.reachable {
                    Text("Reasoning: \(s.reasoningModel ?? "none") · Grounding: \(s.groundingModel ?? "none")").font(T.caption)
                }
                Button("Check again") { Task { await m.refreshProviderHealth() } }.buttonStyle(PearlButton())
            }
        }
        ProviderHealthPanel()
        Heading(kicker: "LEARNING", title: "Execution strategies", sub: "What worked, what failed and your corrections. No typed text, passwords or screenshots are stored.")
        Stepper("Keep for \(rt.strategies.retentionDays) days", value: Binding(get: { rt.strategies.retentionDays },
                                                                               set: { rt.strategies.setRetention(days: $0); m.refresh() }), in: 1...365)
        let entries = m.revision >= 0 ? rt.strategies.entries.suffix(40).reversed() : []
        ForEach(Array(entries), id: \.id) { e in
            HStack(alignment: .top) {
                Text(e.kind.rawValue).font(T.caption).foregroundStyle(T.muted).frame(width: 70, alignment: .leading)
                Text(e.summary).font(T.caption).textSelection(.enabled)
                Spacer()
                Button("Delete") { rt.strategies.delete(e.id); m.refresh() }.buttonStyle(.link)
            }
        }
        Button("Delete all strategies") { rt.strategies.deleteAll(); m.refresh() }.buttonStyle(PearlButton())
        Heading(kicker: "AUDIT", title: "Activity log", sub: "Every action any engine attempted, with its authorization outcome. Field contents are never logged.")
        ForEach(Array(rt.activity.all.suffix(25).reversed().enumerated()), id: \.offset) { _, a in
            Text("\(a.at.formatted(date: .omitted, time: .standard))  \(a.engine.rawValue)  \(a.verb) “\(a.target)” \(a.app) — \(a.outcome)")
                .font(T.mono).foregroundStyle(T.muted)
        }
        Button("Clear activity log") { rt.activity.clear(); m.refresh() }.buttonStyle(PearlButton())
    }
}

/// Strip shown at the top of Activity: mode, live agents, approvals, emergency stop.
struct AgentControlStrip: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var rt = Beta2Runtime.shared
    @State private var objective = ""
    @State private var clarificationAnswer = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(m.operatingMode.displayName) mode").font(T.caption).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(T.graphite2, in: Capsule())
                Text("\(rt.activeLoopIDs.count) agent(s) working").font(T.caption).foregroundStyle(T.muted)
                if let h = InputLease.shared.currentHolder { Text("input: \(h.prefix(10))").font(T.caption).foregroundStyle(T.muted) }
                Spacer()
                if rt.emergencyStopped {
                    Button("Release stop") { rt.releaseEmergencyStop() }.buttonStyle(PearlButton())
                } else {
                    Button("Stop everything") { rt.engageEmergencyStop(m) }.buttonStyle(PearlButton(prominent: true))
                        .keyboardShortcut(".", modifiers: [.command, .shift])
                }
            }
            if let p = rt.pendingApproval {
                HStack {
                    Text("Approval needed: \(p.why)").font(T.caption)
                    Spacer()
                    Button("Deny") { rt.denyPending(m) }.buttonStyle(PearlButton())
                    Button("Approve once") { rt.approvePending(m) }.buttonStyle(PearlButton(prominent: true))
                }.padding(8).background(T.graphite2, in: RoundedRectangle(cornerRadius: 8))
            }
            if let p = rt.pendingClarification {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Clarification needed: \(p.question)").font(T.caption)
                    HStack {
                        TextField("Your answer…", text: $clarificationAnswer).textFieldStyle(.roundedBorder)
                        Button("Reply") {
                            rt.replyToClarification(m, answer: clarificationAnswer)
                            clarificationAnswer = ""
                        }.buttonStyle(PearlButton(prominent: true)).disabled(clarificationAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Cancel task") { rt.cancelClarification(m); clarificationAnswer = "" }.buttonStyle(PearlButton())
                    }
                }.padding(8).background(T.graphite2, in: RoundedRectangle(cornerRadius: 8))
            }
            ForEach(rt.activeLoopIDs, id: \.self) { id in
                HStack {
                    Text(m.tasks.get(id)?.objective ?? id).lineLimit(1).font(T.caption)
                    Text(rt.progress[id] ?? "").font(T.caption).foregroundStyle(T.muted).lineLimit(1)
                    Spacer()
                    Button("Pause") { m.pause(id) }.buttonStyle(.link)
                    Button("Resume") { m.resume(id) }.buttonStyle(.link)
                    Button("Cancel") { m.cancel(id) }.buttonStyle(.link)
                }
            }
            HStack {
                TextField("Universal objective (any app)…", text: $objective).textFieldStyle(.roundedBorder)
                Button("Run") {
                    let t = objective.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !t.isEmpty, t.count <= 4_000, !m.currentID.isEmpty else { return }
                    rt.runObjective(t, conversation: m.currentID, model: m); objective = ""
                }.buttonStyle(PearlButton(prominent: true)).disabled(m.currentID.isEmpty || rt.emergencyStopped)
                if let first = rt.activeLoopIDs.first {
                    Button("Send as correction") {
                        let t = objective.trimmingCharacters(in: .whitespacesAndNewlines); guard !t.isEmpty else { return }
                        rt.amend(first, t); objective = ""
                    }.buttonStyle(PearlButton())
                }
            }
        }.padding(14)
    }
}

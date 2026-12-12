import AppKit
import Foundation
import ThozhaAX
import ThozhaCore

/// Fail closed if the fixture window stops being the observed target.
private struct FixtureAX: DesktopEnvironment {
    let token: String
    let ax = AXEnvironment()
    func observe(app: String?) async throws -> Observation {
        let obs = try await ax.observe(app: "TextEdit")
        guard obs.window.contains(token) else { throw ObservationError.notReady("disposable TextEdit window") }
        return obs
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        guard obs.window.contains(token) else { return false }
        let fresh = try await observe(app: obs.app)
        guard fresh.window == obs.window else { return false }
        var rebound: UIElement?
        if let element {
            let matches = fresh.elements.filter { $0.role == element.role && $0.label == element.label && $0.enabled }
            guard matches.count == 1 else { return false }
            rebound = matches[0]
        }
        guard (step.action == "type" && step.text?.trimmingCharacters(in: .whitespacesAndNewlines) == "Juniper Ridge") ||
              (step.action == "key" && ["cmd+s", "cmd+a", "cmd+right", "end"].contains(step.text?.lowercased() ?? "")) ||
              (step.action == "menu" && step.target == "File > Save") else { return false }
        return try await ax.perform(step, on: rebound, in: fresh)
    }
}

private final class ActionTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var timestamps: [Int] = []
    func append(_ value: Int) { lock.lock(); defer { lock.unlock() }; timestamps.append(value) }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return timestamps }
}

func teamDesktop(provider: ReasoningProvider, root: URL) async -> [String: Any] {
    guard AXEnvironment.trusted else { return ["error": "Accessibility not granted to acceptance executable"] }
    let token = "Thozha-Team-\(UUID().uuidString)"
    let file = root.appendingPathComponent(token + ".txt")
    let ax = FixtureAX(token: token)
    var rows: [[String: Any]] = []
    do {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "".write(to: file, atomically: true, encoding: .utf8)
        guard let app = AXEnvironment.installedURL("TextEdit") else { throw ObservationError.appNotFound("TextEdit") }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: config)
        for _ in 0..<20 {
            if (try? await ax.observe(app: "TextEdit")) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let cases = [
            ("Type Juniper Ridge into the current document and save it", "", "Juniper Ridge"),
            ("Do that again, replacing the current text rather than appending, and save", "Previous user objective: Type Juniper Ridge into the current document and save it.", "Juniper Ridge")
        ]
        for (objective, context, expected) in cases {
            let engine = ObjectiveEngine(env: ax, planner: ModelPlanner(provider: provider))
            engine.requestApproval = { _, _ in false }
            engine.maxPlannerCalls = 2
            let start = DispatchTime.now().uptimeNanoseconds
            let times = ActionTimes()
            engine.onActionAccepted = { _, _, _ in times.append(Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)) }
            let before = (try? Data(contentsOf: file)) ?? Data()
            let result = await engine.run(objective: objective, app: "TextEdit", context: context)
            let elapsed = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            for _ in 0..<20 {
                if (try? String(contentsOf: file, encoding: .utf8)) == expected { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let independentlyRead = try Data(contentsOf: file)
            let ticks = times.values
            rows.append(["objective": objective, "status": result.status.rawValue, "summary": result.summary,
                         "total_ms": elapsed, "planner_calls": result.plannerCalls, "observations": result.observations,
                         "accepted_actions": ticks.count, "first_action_ms": ticks.first ?? -1,
                         "inter_action_ms": zip(ticks.dropFirst(), ticks).map { $0 - $1 },
                         "fresh_exact_saved_bytes": independentlyRead == Data(expected.utf8) && before != independentlyRead,
                         "final_bytes_match": independentlyRead == Data(expected.utf8),
                         "trace": result.trace.map { "\($0.step.action): \($0.outcome.rawValue) — \($0.note)" }])
            if independentlyRead != Data(expected.utf8) { break }
        }
        if let obs = try? await ax.observe(app: "TextEdit"),
           (try? String(contentsOf: file, encoding: .utf8)) == "Juniper Ridge" {
            _ = try? await ax.ax.perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: obs)
        }
    } catch { return ["rows": rows, "error": "\(error)"] }
    return ["rows": rows]
}

func teamAgents(provider: ReasoningProvider, paths: AppPaths) async -> [String: Any] {
    let store = TaskStore(paths: paths)
    let memory = MemoryStore(paths: paths)
    let start = Date()
    let cases = [("agent-a", "design.txt", "North Star"), ("agent-b", "materials.txt", "Blue Harbor")]
    return await withTaskGroup(of: [String: Any].self, returning: [String: Any].self) { group in
        for (conversation, file, marker) in cases {
            group.addTask {
                let workspace = paths.root.appendingPathComponent(conversation)
                let supervisor = Supervisor(tasks: store, provider: provider, memory: memory)
                let id = await supervisor.run(objective: "Create \(file) with exactly these bytes: \(marker). Do not create any other files. Review the artifact after creation.", conversation: conversation, workspace: workspace)
                let children = store.children(of: id)
                let parent = store.get(id)
                let bytes = try? Data(contentsOf: workspace.appendingPathComponent(file))
                return ["conversation": conversation, "state": parent?.state.rawValue ?? "missing",
                        "result": parent?.result ?? "", "children": children.map { "\($0.role):\($0.state.rawValue)" },
                        "ownership_verified": parent?.conversationID == conversation && !children.isEmpty && children.allSatisfy { $0.conversationID == conversation },
                        "artifact_bytes_verified": bytes == Data(marker.utf8)]
            }
        }
        var rows: [[String: Any]] = []
        for await row in group { rows.append(row) }
        return ["ms": Int(Date().timeIntervalSince(start) * 1000), "rows": rows]
    }
}

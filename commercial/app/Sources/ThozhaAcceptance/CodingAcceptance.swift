import Foundation
import ThozhaCore

/// Real coding-agent acceptance against the installed official CLI, in disposable
/// directories under the temporary acceptance root. Classification: automated integration
/// (real CLI process, real files) — not signed-app, not voice.
/// Env: THOZHA_CODING_TOOL=codex|claude (default codex); THOZHA_CODING_CASES=build,fix,cancel,web
func codingAcceptance(paths: AppPaths) async -> [String: Any] {
    let env = ProcessInfo.processInfo.environment
    let tool: CLITool = env["THOZHA_CODING_TOOL"] == "claude" ? .claude : .codex
    let cases = Set((env["THOZHA_CODING_CASES"] ?? "build,fix,cancel").split(separator: ",").map(String.init))
    let store = TaskStore(paths: paths)
    let agent = CodingAgent(tasks: store, backend: .cli(tool))
    var out: [String: Any] = ["tool": agent.providerName]

    func row(_ id: String, _ t0: Date) -> [String: Any] {
        let t = store.get(id)
        let ev = t?.events ?? []
        return ["state": t?.state.rawValue ?? "?", "seconds": Int(Date().timeIntervalSince(t0)),
                "progress_events": ev.filter { ["command", "files", "message"].contains($0.kind) }.count,
                "first_progress_s": ev.first { ["command", "files", "message"].contains($0.kind) }.map { Int($0.at.timeIntervalSince(t0)) } as Any,
                "verify": ev.filter { $0.kind == "verify" }.map(\.detail),
                "files": (t?.artifacts ?? []).map { URL(fileURLWithPath: $0).lastPathComponent },
                "result": String((t?.result ?? "").prefix(300))]
    }

    if cases.contains("build") {
        let ws = try! WorkspacePolicy.newProject(paths, objective: "word counter")
        let r = CodingRequest(operation: .build, objective: "Create a small Python command-line app wordcount.py that prints the number of words in a file given as argument, with unittest tests in test_wordcount.py.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date()
        await agent.run(t.id, r, handle: CodingProcess())
        out["build_python"] = row(t.id, t0)
    }
    if cases.contains("web") {
        let ws = try! WorkspacePolicy.newProject(paths, objective: "portfolio site")
        let r = CodingRequest(operation: .build, objective: "Create a simple static one-page portfolio website (index.html + style.css) for a fictional developer named Asha.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date()
        await agent.run(t.id, r, handle: CodingProcess())
        out["build_web"] = row(t.id, t0)
    }
    if cases.contains("fix") {
        let ws = try! WorkspacePolicy.newProject(paths, objective: "buggy calc")
        try? "def add(a, b):\n    return a - b\n".write(to: ws.appendingPathComponent("calc.py"), atomically: true, encoding: .utf8)
        try? "import unittest\nfrom calc import add\n\nclass T(unittest.TestCase):\n    def test_add(self):\n        self.assertEqual(add(2, 3), 5)\n\nif __name__ == '__main__':\n    unittest.main()\n".write(to: ws.appendingPathComponent("test_calc.py"), atomically: true, encoding: .utf8)
        // Make the seeded files older so modification is detectable.
        for f in ["calc.py", "test_calc.py"] { try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: ws.appendingPathComponent(f).path) }
        let r = CodingRequest(operation: .fix, objective: "The add function in calc.py returns the wrong result; test_calc.py fails. Fix the bug.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date()
        await agent.run(t.id, r, handle: CodingProcess())
        var x = row(t.id, t0)
        x["calc_py"] = (try? String(contentsOf: ws.appendingPathComponent("calc.py"), encoding: .utf8)) ?? ""
        out["fix_bug"] = x
    }
    if cases.contains("cancel") {
        let ws = try! WorkspacePolicy.newProject(paths, objective: "cancel probe")
        let r = CodingRequest(operation: .build, objective: "Create a Python project with 10 modules, each with thorough docstrings and unittest tests, implementing a small inventory system.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date(); let h = CodingProcess()
        let run = Task { await agent.run(t.id, r, handle: h) }
        try? await Task.sleep(for: .seconds(12))
        let pid = h.processID
        let tree = CodingProcess.descendants(of: pid) + [pid]
        store.setState(t.id, .cancelled, result: "Cancelled by user")
        h.cancel()
        _ = await run.value
        try? await Task.sleep(for: .seconds(4))
        var x = row(t.id, t0)
        x["pid"] = Int(pid); x["tree_size_at_cancel"] = tree.count
        x["alive_after_cancel"] = tree.filter { CodingProcess.isAlive($0) }.map(Int.init)
        out["cancel"] = x
    }
    return out
}

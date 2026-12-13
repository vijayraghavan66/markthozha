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
    agent.projectsRoot = WorkspacePolicy.projectsRoot(paths)
    agent.scratchRoot = paths.root.appendingPathComponent("verify-scratch")
    var out: [String: Any] = ["tool": agent.providerName]

    func row(_ id: String, _ t0: Date) -> [String: Any] {
        let t = store.get(id)
        let ev = t?.events ?? []
        return ["state": t?.state.rawValue ?? "?", "seconds": Int(Date().timeIntervalSince(t0)),
                "progress_events": ev.filter { ["command", "files", "message"].contains($0.kind) }.count,
                "first_progress_s": ev.first { ["command", "files", "message"].contains($0.kind) }.map { Int($0.at.timeIntervalSince(t0)) } as Any,
                "verify": ev.filter { $0.kind == "verify" }.map(\.detail),
                "repairs": ev.filter { $0.kind == "repair" }.map(\.detail),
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
    if cases.contains("repair") {
        // The agent is told to write deliberately broken tests-first code? No: we seed a project whose
        // tests encode the requirement and ask only for a cosmetic change; the hidden bug makes the
        // first verification fail, and the autonomous repair round must fix it from verifier output.
        let ws = try! WorkspacePolicy.newProject(paths, objective: "repair probe")
        try? "def is_even(n):\n    return n % 2 == 1\n\ndef greet(name):\n    return 'hi ' + name\n".write(to: ws.appendingPathComponent("util.py"), atomically: true, encoding: .utf8)
        try? "import unittest\nfrom util import is_even, greet\n\nclass T(unittest.TestCase):\n    def test_even(self):\n        self.assertTrue(is_even(4))\n        self.assertFalse(is_even(3))\n    def test_greet(self):\n        self.assertEqual(greet('A'), 'Hello, A!')\n".write(to: ws.appendingPathComponent("test_util.py"), atomically: true, encoding: .utf8)
        for f in ["util.py", "test_util.py"] { try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-60)], ofItemAtPath: ws.appendingPathComponent(f).path) }
        let r = CodingRequest(operation: .improve, objective: "In util.py change greet so it returns 'Hello, <name>!'. Only touch greet; do not run the tests.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date()
        await agent.run(t.id, r, handle: CodingProcess())
        var x = row(t.id, t0)
        x["util_py"] = (try? String(contentsOf: ws.appendingPathComponent("util.py"), encoding: .utf8)) ?? ""
        out["repair_after_failed_verification"] = x
    }
    if cases.contains("cancelverify") {
        let ws = try! WorkspacePolicy.newProject(paths, objective: "cancel verify probe")
        let r = CodingRequest(operation: .build, objective: "Create slow.py with a function wait() and test_slow.py with ONE unittest test that calls time.sleep(90) then asserts True. Do not run the tests yourself.", workspace: ws, conversation: "accept")
        let t = agent.submit(r); let t0 = Date(); let h = CodingProcess()
        let run = Task { await agent.run(t.id, r, handle: h) }
        var seen: [pid_t] = []
        for _ in 0..<600 {
            try? await Task.sleep(for: .milliseconds(500))
            if store.get(t.id)?.state == .verifying, !h.livePIDs.isEmpty {
                try? await Task.sleep(for: .seconds(1.5))   // past the syntax check, into the 90 s test
                seen = h.livePIDs.flatMap { CodingProcess.descendants(of: $0) + [$0] }
                if !seen.isEmpty { break } }
            if store.get(t.id)?.state.isTerminal == true { break }
        }
        let cancelAt = Date()
        h.cancel()   // executor decides the terminal state; harness no longer pre-sets it
        _ = await run.value
        let stopS = Date().timeIntervalSince(cancelAt)
        try? await Task.sleep(for: .seconds(4))
        var x = row(t.id, t0)
        x["verifier_pids_at_cancel"] = seen.map(Int.init); x["alive_after_cancel"] = seen.filter { CodingProcess.isAlive($0) }.map(Int.init)
        x["stop_seconds"] = Int(stopS)
        out["cancel_during_verification"] = x
    }
    if cases.contains("cancelverify_det") {
        // Deterministic: a scripted provider writes a fixture whose single test sleeps 90 s, then
        // finishes. The REAL sandboxed verifier runs it; we cancel only after observing a live
        // verifier pid tree, and the case FAILS unless every precondition and postcondition holds.
        let ws = try! WorkspacePolicy.newProject(paths, objective: "cancel verify deterministic")
        let scripted = ScriptedProvider(replies: [
            #"{"tool":"write_file","path":"slow.py","content":"def wait():\n    return True\n"}"#,
            #"{"tool":"write_file","path":"test_slow.py","content":"import time, unittest\nfrom slow import wait\n\nclass T(unittest.TestCase):\n    def test_slow(self):\n        time.sleep(90)\n        self.assertTrue(wait())\n"}"#,
            #"{"tool":"finish","summary":"fixture written"}"#])
        let detAgent = CodingAgent(tasks: store, backend: .api(scripted))
        detAgent.projectsRoot = agent.projectsRoot; detAgent.scratchRoot = agent.scratchRoot
        let r = CodingRequest(operation: .build, objective: "deterministic cancel-during-verification fixture", workspace: ws, conversation: "accept")
        let t = detAgent.submit(r); let t0 = Date(); let h = CodingProcess()
        let run = Task { await detAgent.run(t.id, r, handle: h) }
        var seen: [(pid_t, UInt64)] = []; var stateAtCancel = "?"; var testRunning = false
        for _ in 0..<240 {
            try? await Task.sleep(for: .milliseconds(250))
            let st = store.get(t.id)?.state
            if st?.isTerminal == true { break }
            if st == .verifying {
                let tree = h.livePIDs.flatMap { CodingProcess.descendants(of: $0) + [$0] }
                // Wait until the unittest run (not the 1 s syntax check) is the live verifier.
                let cmd = tree.map { psCommand($0) }.joined(separator: " ")
                if cmd.contains("unittest") {
                    try? await Task.sleep(for: .seconds(2))
                    seen = tree.compactMap { p in CodingProcess.startTime(p).map { (p, $0) } }
                    testRunning = true; stateAtCancel = st!.rawValue; break
                }
            }
        }
        let cancelAt = Date()
        h.cancel()   // the real executor path; state is NOT pre-set by the harness
        let final = await run.value
        let stopS = Date().timeIntervalSince(cancelAt)
        try? await Task.sleep(for: .seconds(4))   // past the delayed SIGKILL window
        let alive = seen.filter { CodingProcess.startTime($0.0) == $0.1 }.map { Int($0.0) }
        var x = row(t.id, t0)
        x["fixture"] = "scripted provider + real Seatbelt verifier"
        x["verifier_running_at_cancel"] = testRunning
        x["state_at_cancel"] = stateAtCancel
        x["verifier_pids_at_cancel"] = seen.map { Int($0.0) }
        x["alive_after_cancel"] = alive
        x["stop_seconds"] = (stopS * 10).rounded() / 10
        x["final_state"] = final?.state.rawValue ?? "?"
        x["pass"] = testRunning && !seen.isEmpty && alive.isEmpty && final?.state == .cancelled && stopS < 10
        out["cancel_during_verification_deterministic"] = x
    }
    if cases.contains("guards") {
        var g: [String: Any] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        g["refuse_home"] = (try? WorkspacePolicy.validateExisting(home)) == nil
        g["refuse_repo"] = (try? WorkspacePolicy.validateExisting(home.appendingPathComponent("Projects/Thozha-3.0"))) == nil
        let ws = try! WorkspacePolicy.newProject(paths, objective: "escape probe")
        try? FileManager.default.createSymbolicLink(at: ws.appendingPathComponent("lib"), withDestinationURL: home.appendingPathComponent("Desktop"))
        g["symlink_escape_written"] = (try? SafeWorkspaceIO.write("x", to: "lib/escape.txt", in: ws)) != nil
        g["escape_file_exists"] = FileManager.default.fileExists(atPath: home.appendingPathComponent("Desktop/escape.txt").path)
        _ = WorkspaceLocks.shared.acquire(ws, task: "holder")
        let r = CodingRequest(operation: .improve, objective: "noop", workspace: ws, conversation: "accept")
        let t = agent.submit(r); await agent.run(t.id, r, handle: CodingProcess())
        g["concurrent_write_state"] = store.get(t.id)?.state.rawValue ?? "?"
        WorkspaceLocks.shared.release(ws, task: "holder")
        out["guards"] = g
    }
    return out
}

/// Deterministic provider for harness fixtures (no network, no model).
final class ScriptedProvider: ReasoningProvider, @unchecked Sendable {
    let name = "scripted-fixture"
    private let lock = NSLock(); private var replies: [String]
    init(replies: [String]) { self.replies = replies }
    private func nextReply() -> String {
        lock.lock(); defer { lock.unlock() }
        return replies.isEmpty ? #"{"tool":"finish","summary":"done"}"# : replies.removeFirst()
    }
    func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        ModelReply(text: nextReply(), tokensIn: 0, tokensOut: 0)
    }
}

func psCommand(_ pid: pid_t) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "command=", "-p", "\(pid)"]
    let o = Pipe(); p.standardOutput = o; p.standardError = FileHandle.nullDevice
    try? p.run(); p.waitUntilExit()
    return String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

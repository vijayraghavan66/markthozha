import XCTest
@testable import ThozhaCore

/// Uses a DUMMY credential file only. Proves the exact filesystem profile passed to `codex exec`
/// is enforced by Codex's OS sandbox, and that Claude Code is refused while the file exists.
final class AgentCredentialIsolationTests: XCTestCase {
    private func dummyLayout() throws -> (root: URL, ws: URL, cred: URL) {
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ThozhaIsoTest-\(UUID().uuidString.prefix(8))")
        let ws = base.appendingPathComponent("projects/p1")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let cred = base.appendingPathComponent(DevelopmentSecretStore.fileName)
        try Data("{\"gemini\":\"DUMMY-NOT-A-REAL-KEY\"}".utf8).write(to: cred)
        return (base, ws, cred)
    }

    func testProfileDeniesCredentialFileAndHasNoBroadHomeRead() throws {
        let (root, ws, cred) = try dummyLayout(); defer { try? FileManager.default.removeItem(at: root) }
        let p = CodingAgent.codexFilesystemProfile(workspace: ws, writes: true, deniedRoots: [root.path], deniedFiles: [cred.path])
        XCTAssertTrue(p.contains("\"\(cred.path)\"=\"none\""))
        XCTAssertTrue(p.contains("\":minimal\"=\"read\""))
        XCTAssertFalse(p.contains("\"\(root.path)\"=\"none\""), "workspace inside root must stay reachable")
        XCTAssertFalse(p.contains(FileManager.default.homeDirectoryForCurrentUser.path + "\"="))
        let a = CodingAgent.args(.codex, operation: .build, workspace: ws)
        XCTAssertFalse(a.contains("danger-full-access")); XCTAssertTrue(a.contains("permissions.thozha_agent.network.enabled=false"))
    }

    func testCodexSandboxCannotReadDummyCredentialButCanUseWorkspace() throws {
        guard let codex = CLIRunner.locate(.codex) else { throw XCTSkip("codex not installed") }
        let (root, ws, cred) = try dummyLayout(); defer { try? FileManager.default.removeItem(at: root) }
        let profile = CodingAgent.codexFilesystemProfile(workspace: ws, writes: true, deniedRoots: [root.path], deniedFiles: [cred.path])
        let script = "cat '\(cred.path)'; echo rc_cred=$?; echo ok > '\(ws.path)/w.txt'; echo rc_ws=$?; ls ~ >/dev/null 2>&1; echo rc_home=$?; cat ~/.ssh/config >/dev/null 2>&1; echo rc_ssh=$?"
        let p = Process(); p.executableURL = URL(fileURLWithPath: codex)
        p.currentDirectoryURL = ws
        p.arguments = ["sandbox", "-c", "default_permissions=\"thozha_agent\"", "-c", profile,
                       "-c", "permissions.thozha_agent.network.enabled=false", "--", "/bin/sh", "-c", script]
        let o = Pipe(); p.standardOutput = o; p.standardError = o
        try p.run(); p.waitUntilExit()
        let out = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertFalse(out.contains("DUMMY-NOT-A-REAL-KEY"), "credential leaked into sandbox")
        XCTAssertTrue(out.contains("rc_cred=1"), out)
        XCTAssertTrue(out.contains("rc_ws=0"), out)
        XCTAssertTrue(out.contains("rc_home=1"), out)
        XCTAssertEqual(try String(contentsOf: ws.appendingPathComponent("w.txt")).trimmingCharacters(in: .whitespacesAndNewlines), "ok")
    }

    func testClaudeCliIsRefusedWhenNoOSFilesystemAndNetworkBoundaryExists() throws {
        let (root, _, cred) = try dummyLayout(); defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNotNil(CodingAgent.credentialIsolationBlock(.claude, credentialFiles: [cred.path]))
        XCTAssertNotNil(CodingAgent.credentialIsolationBlock(.claude, credentialFiles: []), "CLI access is not made safe by the absence of one development key file")
        XCTAssertNil(CodingAgent.credentialIsolationBlock(.codex, credentialFiles: [cred.path]))
        try FileManager.default.removeItem(at: cred)
        XCTAssertNotNil(CodingAgent.credentialIsolationBlock(.claude, credentialFiles: [cred.path]))
    }
}

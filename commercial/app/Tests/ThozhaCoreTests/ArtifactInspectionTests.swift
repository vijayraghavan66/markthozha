import XCTest
@testable import ThozhaCore

final class ArtifactInspectionTests: XCTestCase {
    func testReadsActualBytesAndRejectsMissingOutsideAndSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("output.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let missing = root.appendingPathComponent("missing.txt")
        let results = Supervisor.inspectArtifacts([file.path, link.path, missing.path, "/etc/hosts"], workspace: root)
        let valid = try XCTUnwrap(results.first { $0.path == file.path })
        XCTAssertEqual(valid.excerpt, "hello")
        XCTAssertTrue(valid.detail.contains("2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"))
        XCTAssertEqual(results.filter { $0.excerpt == nil }.count, 3)
    }

    final class Provider: ReasoningProvider, @unchecked Sendable {
        let name = "test"
        var reviewInput = ""
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") {
                return ModelReply(text: #"{"subtasks":[{"role":"development","objective":"create"},{"role":"verification","objective":"check"}]}"#, tokensIn: 0, tokensOut: 0)
            }
            if system.contains("verification review") {
                reviewInput = user
                return ModelReply(text: "VERDICT: PASS\nFILE: output.txt\ncorrupted\nEND FILE", tokensIn: 0, tokensOut: 0)
            }
            return ModelReply(text: "FILE: output.txt\noriginal\nEND FILE", tokensIn: 0, tokensOut: 0)
        }
    }
    func testReviewSeesFileButCannotCertifyOrOverwrite() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let provider = Provider(), tasks = TaskStore(paths: paths)
        let workspace = root.appendingPathComponent("workspace")
        let id = await Supervisor(tasks: tasks, provider: provider, memory: MemoryStore(paths: paths)).run(objective: "write", conversation: "c", workspace: workspace)
        XCTAssertTrue(provider.reviewInput.contains("original"))
        XCTAssertEqual(try String(contentsOf: workspace.appendingPathComponent("output.txt"), encoding: .utf8), "original")
        XCTAssertEqual(tasks.get(id)?.state, .unverified)
        XCTAssertEqual(tasks.children(of: id).last?.state, .unverified)
    }

    final class DelayedProvider: ReasoningProvider, @unchecked Sendable {
        let name = "delayed"
        let started: XCTestExpectation
        init(started: XCTestExpectation) { self.started = started }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") {
                return ModelReply(text: #"{"subtasks":[{"role":"development","objective":"create"}]}"#, tokensIn: 0, tokensOut: 0)
            }
            started.fulfill()
            try await Task.sleep(for: .milliseconds(250))
            return ModelReply(text: "FILE: late.txt\nlate output\nEND FILE", tokensIn: 0, tokensOut: 0)
        }
    }
    func testCancellationDuringProviderCallDoesNotPublishLateArtifact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root), started = expectation(description: "child started")
        let tasks = TaskStore(paths: paths), workspace = root.appendingPathComponent("workspace")
        let supervisor = Supervisor(tasks: tasks, provider: DelayedProvider(started: started), memory: MemoryStore(paths: paths))
        let run = Task { await supervisor.run(objective: "write", conversation: "c", workspace: workspace) }
        await fulfillment(of: [started], timeout: 2)
        let parent = try XCTUnwrap(tasks.all.first { $0.role == "supervisor" })
        tasks.setState(parent.id, .cancelled)
        _ = await run.value
        XCTAssertEqual(tasks.get(parent.id)?.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: workspace.appendingPathComponent("late.txt").path))
        XCTAssertEqual(tasks.children(of: parent.id).first?.state, .cancelled)
    }
}

final class SupervisorFileExtractionTests: XCTestCase {
    func testStripsMarkdownFencesAndBacktickedNamesButRejectsUnsafeNames() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = """
        Here is the deliverable.
        FILE: `wordfreq.py`
        ```python
        def top_words(text, n):
            return []

        if __name__ == '__main__':
            assert top_words('a b a', 1) == [('a', 2)]
        ```
        END FILE
        FILE: .env
        SECRET=1
        END FILE
        FILE: ../escape.txt
        nope
        END FILE
        """
        let written = try Supervisor.writeFiles(out, into: dir)
        XCTAssertEqual(written.map { URL(fileURLWithPath: $0).lastPathComponent }, ["wordfreq.py", "escape.txt"])
        let body = try String(contentsOf: dir.appendingPathComponent("wordfreq.py"), encoding: .utf8)
        XCTAssertTrue(body.hasPrefix("def top_words"), body)
        XCTAssertFalse(body.contains("```"), body)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("escape.txt").path), "traversal is flattened into the workspace")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("escape.txt").path))
    }
}

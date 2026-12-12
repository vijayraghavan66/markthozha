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
}

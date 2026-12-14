import Foundation
import XCTest
@testable import ThozhaCore

final class PersistenceReliabilityTests: XCTestCase {
    final class FailingTaskProvider: ReasoningProvider, @unchecked Sendable {
        let name = "fixture"
        let taskFile: URL
        var calls = 0
        init(taskFile: URL) { self.taskFile = taskFile }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            calls += 1
            if system.contains("Split the objective") {
                return ModelReply(text: #"{"subtasks":[{"role":"development","objective":"a"},{"role":"research","objective":"b"}]}"#, tokensIn: 0, tokensOut: 0)
            }
            try FileManager.default.removeItem(at: taskFile)
            try FileManager.default.createDirectory(at: taskFile, withIntermediateDirectories: false)
            return ModelReply(text: "first child", tokensIn: 0, tokensOut: 0)
        }
    }
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testCorruptDataCannotBeOverwrittenByFallback() throws {
        let dir = try temporaryDirectory()
        let url = dir.appendingPathComponent("tasks.json")
        let original = Data("not valid JSON".utf8)
        try original.write(to: url)
        let tasks = TaskStore(paths: AppPaths(root: dir))
        XCTAssertNotNil(tasks.persistenceFailure)
        XCTAssertTrue(PersistenceHealth.shared.messages.contains { $0.contains("tasks.json") })
        tasks.create(objective: "Test", role: "test", conversation: "c")
        XCTAssertNotNil(tasks.persistenceFailure)
        XCTAssertEqual(try Data(contentsOf: url), original)
        try FileManager.default.removeItem(at: url)
        _ = JSONStore<[TaskRecord]>(url: url).load(default: [])
    }

    func testMissingDocumentCanBeCreatedAndReloaded() throws {
        let dir = try temporaryDirectory()
        let paths = AppPaths(root: dir)
        let tasks = TaskStore(paths: paths)
        XCTAssertNil(tasks.persistenceFailure)
        let task = tasks.create(objective: "Test", role: "test", conversation: "c")
        XCTAssertNil(tasks.persistenceFailure)
        XCTAssertEqual(TaskStore(paths: paths).get(task.id)?.objective, "Test")
    }

    func testTaskResultsPreserveOrdinaryOrderNumbersAndEmailAddresses() throws {
        let dir = try temporaryDirectory()
        let tasks = TaskStore(paths: AppPaths(root: dir))
        let task = tasks.create(objective: "Read fixture receipt", role: "research", conversation: "fixture")
        let result = "Receipt 1234567890123 belongs to alex@example.com; key=sk-123456789012345678901234"
        tasks.setState(task.id, .done, result: result)
        let saved = try XCTUnwrap(tasks.get(task.id)?.result)
        XCTAssertTrue(saved.contains("1234567890123"))
        XCTAssertTrue(saved.contains("alex@example.com"))
        XCTAssertFalse(saved.contains("sk-123456789012345678901234"))
    }

    func testDurableTaskCreationRefusesCorruptStoreWithoutAddingMemoryRecord() throws {
        let dir = try temporaryDirectory()
        let file = AppPaths(root: dir).file("tasks.json")
        let original = Data("corrupt".utf8)
        try original.write(to: file)
        let tasks = TaskStore(paths: AppPaths(root: dir))
        XCTAssertNil(tasks.createDurable(objective: "open a page", role: "browser", conversation: "c"))
        XCTAssertTrue(tasks.all.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testDurableTaskCreationCanBeRecoveredFromDisk() throws {
        let dir = try temporaryDirectory(), paths = AppPaths(root: dir)
        let tasks = TaskStore(paths: paths)
        let task = try XCTUnwrap(tasks.createDurable(objective: "open a page", role: "browser", conversation: "c"))
        let reloaded = try XCTUnwrap(TaskStore(paths: paths).get(task.id))
        XCTAssertEqual(reloaded.id, task.id)
        XCTAssertEqual(reloaded.objective, task.objective)
        XCTAssertEqual(reloaded.role, task.role)
        XCTAssertEqual(reloaded.state, .queued)
    }

    func testWriteFailureIsObservableAndCanBeRetried() throws {
        let dir = try temporaryDirectory()
        let parent = dir.appendingPathComponent("parent")
        try Data("file".utf8).write(to: parent)
        let store = JSONStore<[String]>(url: parent.appendingPathComponent("data.json"))
        XCTAssertThrowsError(try store.save(["one"]))
        XCTAssertNotNil(store.lastFailure)
        try FileManager.default.removeItem(at: parent)
        try store.save(["one"])
        XCTAssertNil(store.lastFailure)
        XCTAssertEqual(store.load(default: []), ["one"])
    }

    func testHealthChangesNotifyOnFailureAndRecovery() throws {
        let dir = try temporaryDirectory()
        let parent = dir.appendingPathComponent("parent")
        try Data("file".utf8).write(to: parent)
        let store = JSONStore<[String]>(url: parent.appendingPathComponent("data.json"))
        let failed = expectation(description: "failure notification")
        let recovered = expectation(description: "recovery notification")
        let token = NotificationCenter.default.addObserver(forName: PersistenceHealth.changeNotification, object: nil, queue: nil) { _ in
            if store.lastFailure != nil { failed.fulfill() } else { recovered.fulfill() }
        }
        defer { NotificationCenter.default.removeObserver(token) }
        XCTAssertThrowsError(try store.save(["one"]))
        wait(for: [failed], timeout: 2)
        try FileManager.default.removeItem(at: parent)
        try store.save(["one"])
        wait(for: [recovered], timeout: 2)
    }

    func testSupervisorDoesNotStartWithCorruptTasks() async throws {
        let dir = try temporaryDirectory()
        let paths = AppPaths(root: dir)
        try Data("corrupt".utf8).write(to: paths.file("tasks.json"))
        let tasks = TaskStore(paths: paths)
        let provider = FailingTaskProvider(taskFile: paths.file("tasks.json"))
        let id = await Supervisor(tasks: tasks, provider: provider, memory: MemoryStore(paths: paths))
            .run(objective: "test", conversation: "c", workspace: dir.appendingPathComponent("work"))
        XCTAssertEqual(provider.calls, 0)
        XCTAssertEqual(tasks.get(id)?.state, .interrupted)
        XCTAssertFalse(tasks.retryPersistence())
        XCTAssertEqual(try String(contentsOf: paths.file("tasks.json"), encoding: .utf8), "corrupt")
        try FileManager.default.removeItem(at: paths.file("tasks.json"))
        _ = JSONStore<[TaskRecord]>(url: paths.file("tasks.json")).load(default: [])
    }

    func testSupervisorStopsAfterChildWhenCheckpointCannotPersist() async throws {
        let dir = try temporaryDirectory()
        let paths = AppPaths(root: dir)
        let tasks = TaskStore(paths: paths)
        let provider = FailingTaskProvider(taskFile: paths.file("tasks.json"))
        let id = await Supervisor(tasks: tasks, provider: provider, memory: MemoryStore(paths: paths))
            .run(objective: "test", conversation: "c", workspace: dir.appendingPathComponent("work"))
        XCTAssertEqual(provider.calls, 2, "second child must not start")
        XCTAssertEqual(tasks.get(id)?.state, .interrupted)
        XCTAssertNotNil(tasks.persistenceFailure)
        try FileManager.default.removeItem(at: paths.file("tasks.json"))
        XCTAssertTrue(tasks.retryPersistence())
        XCTAssertEqual(TaskStore(paths: paths).get(id)?.state, .interrupted)
    }
}

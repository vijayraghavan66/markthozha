import XCTest
@testable import ThozhaCore

final class AgentSupervisorTests: XCTestCase {
    private actor RunCounter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    func testCancellingPausedTaskIsTerminalAndNotResumable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-supervisor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskStore(paths: AppPaths(root: root))
        let supervisor = AgentSupervisor(store: store, maxConcurrent: 2)
        let count = RunCounter()
        let work: AgentSupervisor.Work = { _, _, _ in await count.increment(); return (.done, "x") }
        let id = supervisor.spawn(objective: "fixture", role: "universal", conversation: "t", work: { _, _, _ in (.paused, "waiting") })
        for _ in 0..<100 { if store.get(id)?.state == .paused { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        supervisor.checkpoint(id, "{\"step\":2}", progress: "step 2")
        supervisor.cancel(id)
        XCTAssertEqual(store.get(id)?.state, .cancelled)
        XCTAssertNil(store.get(id)?.checkpoint)
        XCTAssertEqual(store.get(id)?.resumable, false)
        supervisor.resume(id, work: work)
        try await Task.sleep(nanoseconds: 150_000_000)
        let runs = await count.value
        XCTAssertEqual(runs, 0, "a cancelled task must not run again")
        XCTAssertFalse(supervisor.isCancelled(id), "no leaked cancelled marker")
    }

    func testConcurrentResumeCannotScheduleTheSameTaskTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-supervisor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskStore(paths: AppPaths(root: root))
        let supervisor = AgentSupervisor(store: store, maxConcurrent: 2)
        let count = RunCounter()
        let work: AgentSupervisor.Work = { _, _, _ in
            await count.increment()
            try? await Task.sleep(nanoseconds: 100_000_000)
            return (.done, "finished")
        }

        let id = supervisor.spawn(objective: "fixture", role: "universal", conversation: "test", work: work)
        supervisor.resume(id, work: work)
        for _ in 0..<100 {
            if store.get(id)?.state.isTerminal == true { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let runs = await count.value
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(store.get(id)?.state, .done)
        XCTAssertEqual(supervisor.activeCount, 0)
    }

    func testExplicitClarificationResumeWaitsForPausedWorkerToFinish() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-supervisor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskStore(paths: AppPaths(root: root))
        let supervisor = AgentSupervisor(store: store, maxConcurrent: 2)
        let count = RunCounter()
        let paused: AgentSupervisor.Work = { _, _, _ in
            await count.increment()
            try? await Task.sleep(nanoseconds: 50_000_000)
            return (.paused, "needs clarification")
        }
        let resumed: AgentSupervisor.Work = { _, _, _ in
            await count.increment()
            return (.done, "completed after clarification")
        }

        let id = supervisor.spawn(objective: "fixture", role: "universal", conversation: "test", work: paused)
        supervisor.resumeAfterCurrentRun(id, work: resumed)
        for _ in 0..<100 {
            if store.get(id)?.state.isTerminal == true { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let runs = await count.value
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(store.get(id)?.state, .done)
        XCTAssertEqual(supervisor.activeCount, 0)
    }
}

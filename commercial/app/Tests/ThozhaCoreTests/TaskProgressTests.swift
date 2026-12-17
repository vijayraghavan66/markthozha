import XCTest
@testable import ThozhaCore

final class TaskProgressTests: XCTestCase {
    func testProgressCountsOnlyPerformedStepsAndNeverInventsTotal() {
        let store = TaskStore(paths: tmpPaths())
        let t = store.create(objective: "Fill form", role: "computer", conversation: "c", resumable: false, checkpoint: nil)
        store.setState(t.id, .running)
        store.event(t.id, "observe", "looked"); store.event(t.id, "executed", "click"); store.event(t.id, "browser-step", "type")
        let p = VoiceTaskProgress.from(store.get(t.id)!)!
        XCTAssertEqual(p.stepsDone, 2)
        XCTAssertNil(p.fraction)
        XCTAssertEqual(p.controls, ["pause", "stop"])
    }

    func testApprovalTakesPriorityAndTerminalTasksHidden() {
        let store = TaskStore(paths: tmpPaths())
        let a = store.create(objective: "A", role: "computer", conversation: "c", resumable: false, checkpoint: nil)
        let b = store.create(objective: "B", role: "universal", conversation: "c", resumable: false, checkpoint: nil)
        store.setState(a.id, .running); store.setState(b.id, .awaitingApproval)
        XCTAssertEqual(VoiceTaskProgress.primary(store.all)?.taskID, b.id)
        XCTAssertEqual(VoiceTaskProgress.primary(store.all)?.controls, ["approve", "deny", "stop"])
        store.setState(b.id, .cancelled); store.setState(a.id, .done)
        XCTAssertNil(VoiceTaskProgress.primary(store.all), "no stale indicator after completion")
    }

    func testPausedTaskOffersResume() {
        let store = TaskStore(paths: tmpPaths())
        let a = store.create(objective: "A", role: "computer", conversation: "c", resumable: true, checkpoint: nil)
        store.setState(a.id, .paused)
        XCTAssertEqual(VoiceTaskProgress.primary(store.all)?.controls, ["resume", "stop"])
    }
}

import Foundation
import XCTest
@testable import ThozhaCore

final class ProductWorkflowTests: XCTestCase {
    func testReviewedSkillRequiresReapprovalAndDoesNotReinterpretArguments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let skills = SkillStore(paths: paths)
        let first = skills.propose(name: "Draft note", from: [DemoEvent(app: "TextEdit", action: "type", target: "Document")])
        skills.approve(first.id)
        let active = try XCTUnwrap(skills.all.first)
        try skills.saveDraft(active, name: "Write note", steps: [PlanStep(action: "type", target: "Document", text: "{title}: {body}")])
        XCTAssertThrowsError(try skills.instantiate(active, ["text1": "Old"]))
        XCTAssertThrowsError(try skills.saveDraft(active, name: "Stale edit", steps: active.steps))
        let reloaded = SkillStore(paths: paths)
        let draft = try XCTUnwrap(reloaded.all.first)
        XCTAssertEqual(draft.status, .proposed)
        XCTAssertEqual(draft.parameters, ["title", "body"])
        XCTAssertEqual(draft.history.last, active.steps)
        reloaded.approve(draft.id)
        let ready = try XCTUnwrap(reloaded.all.first)
        XCTAssertEqual(try reloaded.instantiate(ready, ["title": "{body}", "body": "actual"])[0].text, "{body}: actual")
        XCTAssertThrowsError(try reloaded.instantiate(ready, ["title": "missing body"]))
    }

    func testSupervisorRecoveryClaimIsSingleUseAndDurable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(root: root)
        let tasks = TaskStore(paths: paths)
        let safe = tasks.create(objective: "Review note", role: "supervisor", conversation: "fixture-chat", resumable: true)
        let unsafe = tasks.create(objective: "Review note", role: "supervisor", conversation: "fixture-chat")
        XCTAssertNil(tasks.claimSupervisorResume(unsafe.id))
        XCTAssertEqual(tasks.claimSupervisorResume(safe.id)?.state, .running)
        XCTAssertNil(tasks.claimSupervisorResume(safe.id))
        XCTAssertEqual(TaskStore(paths: paths).get(safe.id)?.state, .running)
    }

    func testRoutineClockAndOvernightQuietHours() {
        XCTAssertEqual(RoutineStore.minuteOfDay(" 6:05 "), 365)
        XCTAssertEqual(RoutineStore.minuteOfDay("23:59"), 1439)
        for bad in ["24:00", "6:60", "6:5", "6::05", "6:", "-1:05", "NaN", "123", "6:05:00"] {
            XCTAssertNil(RoutineStore.minuteOfDay(bad), bad)
        }
        XCTAssertTrue(RoutineStore.inQuiet(120, start: 1320, end: 420))
        XCTAssertFalse(RoutineStore.inQuiet(420, start: 1320, end: 420))
    }
}

import XCTest
@testable import ThozhaCore

final class ObjectiveRecoveryTests: XCTestCase {
    private func obs(_ label: String = "Ready") -> Observation {
        Observation(app: "Notes", window: "Notes", elements: [UIElement(id: "1", role: "statictext", label: label)])
    }

    func testAllCertainStepsContinueFresh() {
        let steps = [CheckpointStep(action: "press", target: "New", outcome: .verified),
                     CheckpointStep(action: "press", target: "Bad", outcome: .failed)]
        XCTAssertTrue(ObjectiveRecoveryPolicy.isSafeToContinue(steps))
        guard case .continueFresh(let skip) = ObjectiveRecoveryPolicy.decide(steps: steps, observation: nil) else { return XCTFail() }
        XCTAssertEqual(skip.count, 1)
    }

    func testUncertainStepWithoutObservationRequiresReview() {
        let steps = [CheckpointStep(action: "press", target: "Send", expect: "value:Sent", outcome: .unverified)]
        XCTAssertFalse(ObjectiveRecoveryPolicy.isSafeToContinue(steps))
        guard case .requireReview = ObjectiveRecoveryPolicy.decide(steps: steps, observation: nil) else { return XCTFail() }
    }

    func testUncertainStepProvenByPostconditionIsNotRepeated() {
        let steps = [CheckpointStep(action: "press", target: "Send", expect: "value:Sent", outcome: .executed)]
        guard case .continueAfterProven(let skip) = ObjectiveRecoveryPolicy.decide(steps: steps, observation: obs("Sent")) else { return XCTFail() }
        XCTAssertEqual(skip.first?.target, "Send")
    }

    func testNonIdempotentUncertainStepNeverRetriedWhenPostconditionAbsent() {
        let steps = [CheckpointStep(action: "press", target: "Send", expect: "value:Sent", outcome: .unverified)]
        guard case .requireReview = ObjectiveRecoveryPolicy.decide(steps: steps, observation: obs("Draft")) else { return XCTFail() }
    }

    func testIdempotentFinalStepMayRetryWhenPostconditionAbsent() {
        let nav = CheckpointStep(action: "navigate", target: "https://example.com", expect: "value:Example", outcome: .unverified)
        XCTAssertEqual(ObjectiveRecoveryPolicy.decide(steps: [nav], observation: obs("Loading")), .retryIdempotent(nav))
    }

    func testStepWithoutExpectationRequiresReview() {
        let steps = [CheckpointStep(action: "navigate", target: "x", outcome: .executed)]
        guard case .requireReview = ObjectiveRecoveryPolicy.decide(steps: steps, observation: obs()) else { return XCTFail() }
    }

    func testCheckpointRoundTripAndLegacyDecode() throws {
        let cp = ComputerObjectiveCheckpoint(objective: "o", app: "Notes", steps: 1,
                                             completed: [CheckpointStep(action: "press", target: "New", outcome: .verified)])
        let back = try JSONDecoder().decode(ComputerObjectiveCheckpoint.self, from: JSONEncoder().encode(cp))
        XCTAssertEqual(back.completed?.count, 1)
        let legacy = #"{"objective":"o","steps":0,"savedAt":0}"#.data(using: .utf8)!
        XCTAssertNil(try JSONDecoder().decode(ComputerObjectiveCheckpoint.self, from: legacy).completed)
    }

    func testCheckpointStepsDropTypedText() {
        let trace = [TraceEntry(step: PlanStep(action: "type", target: "Body", text: "secret", expect: nil), outcome: .executed, ms: 1, note: "")]
        let data = try! JSONEncoder().encode(ObjectiveRecoveryPolicy.checkpointSteps(from: trace))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("secret"))
    }
}

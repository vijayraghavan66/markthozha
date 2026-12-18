import XCTest
@testable import ThozhaCore

/// A canvas-style app: AX exposes almost nothing; text is only visible on screen.
private final class CanvasEnv: DesktopEnvironment, @unchecked Sendable {
    var pressed = 0
    var elements: [UIElement] = [UIElement(id: "w", role: "button", label: "Go", frame: [0, 0, 1, 1])]
    func observe(app: String?) async throws -> Observation {
        Observation(app: "Canvas", window: "Doc", elements: elements)
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        pressed += 1; return true
    }
}

private final class ContextCapturingPlanner: ObjectivePlanner, @unchecked Sendable {
    var sawOCR = false
    let plan: Plan
    init(plan: Plan) { self.plan = plan }
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        if observation.elements.contains(where: { $0.role == OCRAugmentedEnvironment.role && $0.label == "Total 42" }) { sawOCR = true }
        return plan
    }
}

final class OCRPerceptionTests: XCTestCase {
    let lines = [OCRGrounding.Line(text: "Total 42", box: [100, 100, 140, 300], confidence: 0.9),
                 OCRGrounding.Line(text: "Go", box: [10, 10, 20, 20], confidence: 0.9),
                 OCRGrounding.Line(text: "noise", box: [0, 0, 1, 1], confidence: 0.1)]

    func testSparseObservationIsAugmentedAndDuplicatesAndLowConfidenceDropped() async throws {
        let env = OCRAugmentedEnvironment(base: CanvasEnv()) { _ in self.lines }
        let obs = try await env.observe(app: "Canvas")
        let ocr = obs.elements.filter { $0.role == OCRAugmentedEnvironment.role }
        XCTAssertEqual(ocr.map(\.label), ["Total 42"], "AX-known text and low-confidence lines are excluded")
        XCTAssertEqual(env.ocrCalls, 1)
    }

    func testRichObservationSkipsOCR() async throws {
        let base = CanvasEnv()
        base.elements = (0..<6).map { UIElement(id: "\($0)", role: "button", label: "B\($0)") }
        let env = OCRAugmentedEnvironment(base: base) { _ in self.lines }
        _ = try await env.observe(app: "Canvas")
        XCTAssertEqual(env.ocrCalls, 0, "OCR must not run (cost/privacy) when Accessibility is sufficient")
    }

    func testOCRTextNeverSatisfiesPostcondition() {
        let obs = OCRAugmentedEnvironment.merge(Observation(app: "A", window: "W", elements: []), lines: lines, maxLines: 10)
        XCTAssertFalse(obs.has("value:Total 42"))
        XCTAssertFalse(obs.has("ocrtext:total 42"))
    }

    /// Production engine: the planner sees OCR context, but completion requires real AX evidence,
    /// so a run whose only "evidence" is OCR text ends unverified, never verified.
    func testProductionEngineUsesOCRContextWithoutFalseSuccess() async {
        let base = CanvasEnv()
        let env = OCRAugmentedEnvironment(base: base) { _ in self.lines }
        let planner = ContextCapturingPlanner(plan: Plan(steps: [PlanStep(action: "press", target: "Go")],
                                                        completion: "value:Total 42", reason: nil))
        let r = await ObjectiveEngine(env: env, planner: planner).run(objective: "press go and check total", app: "Canvas")
        XCTAssertTrue(planner.sawOCR)
        XCTAssertNotEqual(r.status, .verified, r.summary)
    }

    func testOCRElementCannotBePressedThroughAccessibility() async {
        let base = CanvasEnv()
        let env = OCRAugmentedEnvironment(base: base) { _ in [] }
        let el = UIElement(id: "ocr-0", role: OCRAugmentedEnvironment.role, label: "Total 42")
        do { _ = try await env.perform(PlanStep(action: "press", target: "Total 42"), on: el, in: Observation(app: "A", window: "W", elements: [el])); XCTFail("must throw") }
        catch {}
        XCTAssertEqual(base.pressed, 0)
    }
}

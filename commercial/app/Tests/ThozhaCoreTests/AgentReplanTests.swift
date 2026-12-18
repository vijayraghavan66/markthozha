import XCTest
@testable import ThozhaCore

/// Production-path tests: real Supervisor + TaskStore, scripted provider.
final class AgentReplanTests: XCTestCase {
    final class Prov: ReasoningProvider, @unchecked Sendable {
        let name = "p"; let plan: String; let replanReply: String
        let handler: @Sendable (String) throws -> String
        private let l = NSLock(); var replans = 0; var userCalls: [String] = []
        init(plan: String, replan: String, handler: @escaping @Sendable (String) throws -> String) { self.plan = plan; replanReply = replan; self.handler = handler }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") { return ModelReply(text: plan, tokensIn: 0, tokensOut: 0) }
            if system.contains("sub-task failed") { l.withLock { replans += 1 }; return ModelReply(text: replanReply, tokensIn: 0, tokensOut: 0) }
            l.withLock { userCalls.append(user) }
            return ModelReply(text: try handler(user), tokensIn: 0, tokensOut: 0)
        }
    }
    private func run(_ prov: Prov) async -> (TaskStore, String) {
        let p = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-rp-\(UUID().uuidString)"))
        let t = TaskStore(paths: p)
        let s = Supervisor(tasks: t, provider: prov, memory: MemoryStore(paths: p))
        s.slots = AgentSlots(maxSlots: 4, limit: { 4 }); s.rateLimitBackoff = 0.1
        return (t, await s.run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws")))
    }
    struct Boom: Error, CustomStringConvertible { var description: String { "tool crashed" } }

    func testFailedAgentIsReplannedOnceAndSucceeds() async {
        let prov = Prov(plan: #"{"subtasks":[{"role":"research","objective":"broken","after":[]},{"role":"verification","objective":"check","after":[0]}]}"#,
                        replan: #"{"objective":"alternate approach"}"#) { u in
            if u.contains("Objective: broken") { throw Boom() }
            return "ok"
        }
        let (t, pid) = await run(prov)
        XCTAssertEqual(prov.replans, 1)
        XCTAssertEqual(t.get(pid)?.state, .unverified, "never reported as verified success")
        XCTAssertTrue(t.get(pid)!.events.contains { $0.kind == "replan" })
        XCTAssertTrue(t.children(of: pid).contains { $0.objective == "alternate approach" && $0.state == .done })
    }

    func testUnrecoverableFailureSkipsDependentsButIndependentAgentsFinish() async {
        let prov = Prov(plan: #"{"subtasks":[{"role":"research","objective":"broken","after":[]},{"role":"research","objective":"fine","after":[]},{"role":"development","objective":"needsBroken","after":[0]}]}"#,
                        replan: #"{"giveUp":true}"#) { u in
            if u.contains("Objective: broken") { throw Boom() }
            if u.contains("needsBroken") { XCTFail("dependent of a failed agent must not run") }
            return "fine-result"
        }
        let (t, pid) = await run(prov)
        XCTAssertEqual(t.get(pid)?.state, .failed, "no false success")
        XCTAssertTrue(t.get(pid)!.result!.contains("1 of 3 finished"), t.get(pid)!.result!)
        XCTAssertEqual(t.children(of: pid).first { $0.objective == "fine" }?.state, .done, "independent agent kept")
        XCTAssertNil(t.children(of: pid).first { $0.objective == "needsBroken" && $0.state == .done })
    }

    func testRateLimitIsNotReplanned() async {
        let prov = Prov(plan: #"{"subtasks":[{"role":"research","objective":"lim","after":[]}]}"#, replan: #"{"objective":"x"}"#) { _ in
            throw NSError(domain: "x", code: 429, userInfo: [NSLocalizedDescriptionKey: "HTTP 429 rate limit"])
        }
        let (t, pid) = await run(prov)
        XCTAssertEqual(prov.replans, 0)
        XCTAssertEqual(t.get(pid)?.state, .failed)
    }
}

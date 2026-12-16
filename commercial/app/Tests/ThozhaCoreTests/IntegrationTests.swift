import XCTest
@testable import ThozhaCore

final class IntentTests: XCTestCase {
    func testDecodeRoutes() throws {
        let i = try IntentRouter.decode(#"ok {"route":"computer","reply":"On it","objective":"Make a new TextEdit document","app":"TextEdit","url":null}"#)
        XCTAssertEqual(i.route, .computer); XCTAssertEqual(i.app, "TextEdit"); XCTAssertNil(i.url)
        XCTAssertEqual(try IntentRouter.decode(#"{"route":"explain","objective":"What does Save do?"}"#).route, .explain)
    }
    func testStructuredActionDecodes() throws {
        let i = try IntentRouter.decode(#"{"route":"chat","reply":"Opening","objective":"","action":{"name":"calculate","expression":"24*24*24"}}"#)
        XCTAssertEqual(i.route, .computer); XCTAssertEqual(i.action?["expression"], "24*24*24")
        let bad = try IntentRouter.decode(#"{"route":"chat","objective":"x","action":{"name":"rm -rf"}}"#)
        XCTAssertNil(bad.action); XCTAssertEqual(bad.route, .chat)
    }
    func testMalformedNeverActs() throws {
        XCTAssertEqual(try IntentRouter.decode("Hello Vijay!").route, .chat)
        XCTAssertEqual(try IntentRouter.decode(#"{"route":"agents","reply":"x","objective":""}"#).route, .chat, "action without objective downgraded")
        XCTAssertEqual(try IntentRouter.decode(#"{"route":"rm -rf","reply":"x","objective":"y"}"#).route, .chat)
        XCTAssertNil(try IntentRouter.decode(#"{"route":"browser","objective":"read","url":"file:///etc/passwd"}"#).url)
    }
    func testComputerExecutionPreservesFullOriginalRequestWhenRouterSummarizes() {
        let original = "Use Calculator to multiply 23 by 17, then create a new TextEdit document and save the result."
        let intent = RoutedIntent(route: .computer, objective: "Use Calculator to multiply 23 by 17", app: "Calculator")
        XCTAssertEqual(intent.executionObjective(originalRequest: original), original)
        XCTAssertEqual(intent.executionObjective(originalRequest: "Do that again"), "Do that again",
                       "A short follow-up remains available for conversation-scoped history resolution")
        XCTAssertEqual(RoutedIntent(route: .chat, objective: "short answer").executionObjective(originalRequest: original), "short answer")
    }
    func testSystemPromptCarriesIdentity() {
        let s = IntentRouter.system(identity: Identity.block(name: "Friday"), runningApps: ["TextEdit"], memory: "")
        XCTAssertTrue(s.contains("You are Friday")); XCTAssertTrue(s.contains("Vijay Raghavan P"))
    }
}

final class BrowserPairingStateTests: XCTestCase {
    func testPairingCodeIsSingleUseAndExpires() {
        let suite = "ThozhaPairingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = BrowserPairingState(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let code = try! XCTUnwrap(state.issueCode(now: now))
        XCTAssertEqual(code.count, 8)
        XCTAssertFalse(state.isPaired)
        XCTAssertFalse(state.approve("00000000", clientID: "extension-A", now: now))
        XCTAssertFalse(state.approve(code, clientID: "extension-A", now: now.addingTimeInterval(301)))
        XCTAssertFalse(state.isPaired)
        let next = try! XCTUnwrap(state.issueCode(now: now))
        XCTAssertTrue(state.approve(next, clientID: "extension-A", now: now.addingTimeInterval(10)))
        XCTAssertTrue(state.isPaired)
        XCTAssertEqual(state.pairedClientID, "extension-A")
        XCTAssertFalse(state.accepts("extension-B"))
        XCTAssertFalse(state.approve(next, clientID: "extension-A", now: now.addingTimeInterval(11)))
        _ = state.issueCode(now: now.addingTimeInterval(12))
        XCTAssertFalse(state.accepts("extension-A"), "Starting a new pairing flow must invalidate the previous extension identity")
        state.unpair()
        XCTAssertFalse(state.isPaired)
        let exhausted = try! XCTUnwrap(state.issueCode(now: now))
        for _ in 0..<5 { XCTAssertFalse(state.approve("00000000", clientID: "extension-A", now: now)) }
        XCTAssertFalse(state.approve(exhausted, clientID: "extension-A", now: now))
    }

    func testIsolatedPreviewProfileDoesNotInheritInstalledPairing() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("browser-profile-\(UUID().uuidString)")
        let installedProfile = AppPaths(root: root.appendingPathComponent("installed"))
        let isolatedProfile = AppPaths(root: root.appendingPathComponent("isolated"))
        let installedSuite = try! XCTUnwrap(installedProfile.browserPairingDefaultsSuiteName)
        let isolatedSuite = try! XCTUnwrap(isolatedProfile.browserPairingDefaultsSuiteName)
        XCTAssertNotEqual(installedSuite, isolatedSuite)
        let installedDefaults = try! XCTUnwrap(UserDefaults(suiteName: installedSuite))
        let isolatedDefaults = try! XCTUnwrap(UserDefaults(suiteName: isolatedSuite))
        defer {
            installedDefaults.removePersistentDomain(forName: installedSuite)
            isolatedDefaults.removePersistentDomain(forName: isolatedSuite)
        }

        let installedPairing = BrowserPairingState(defaults: installedDefaults)
        let code = try! XCTUnwrap(installedPairing.issueCode())
        XCTAssertTrue(installedPairing.approve(code, clientID: "fixture-extension"))
        XCTAssertTrue(installedPairing.isPaired)
        XCTAssertFalse(BrowserPairingState(defaults: isolatedDefaults).isPaired)
    }
}

final class LiveParseTests: XCTestCase {
    func testTranscriptionHintsKeepEnglishTamilAndTanglishAppNamesAvailable() {
        let hints = LiveSession.TranscriptionHints.forLanguage(.tamil)
        XCTAssertEqual(hints.languageCodes, ["ta-IN", "en-IN"]); XCTAssertFalse(hints.languageCodes.contains("hi-IN"))
        XCTAssertTrue(hints.customVocabulary.contains("Calculator"))
        XCTAssertEqual(hints.payload["mode"] as? String, "VERBATIM")
    }

    func testParseAsynchronousInteractionStatus() {
        var resume: String?
        let progress = LiveSession.parse(Data(#"{"serverContent":{"interactionStatus":"IN_PROGRESS"}}"#.utf8), resume: &resume)
        let idle = LiveSession.parse(Data(#"{"serverContent":{"interaction_status":"IDLE"}}"#.utf8), resume: &resume)
        XCTAssertTrue(progress.contains { if case .interactionStatus("IN_PROGRESS") = $0 { true } else { false } })
        XCTAssertTrue(idle.contains { if case .interactionStatus("IDLE") = $0 { true } else { false } })
    }
    func testParseEvents() {
        var h: String?
        let audio = Data([1, 2, 3, 4]).base64EncodedString()
        let msg = #"{"serverContent":{"inputTranscription":{"text":"vanakkam"},"modelTurn":{"parts":[{"inlineData":{"data":"\#(audio)"}}]},"turnComplete":true},"sessionResumptionUpdate":{"resumable":true,"newHandle":"H1"}}"#
        let ev = LiveSession.parse(Data(msg.utf8), resume: &h)
        XCTAssertEqual(h, "H1")
        XCTAssertEqual(ev.count, 3)
        if case .userText(let t) = ev[0] { XCTAssertEqual(t, "vanakkam") } else { XCTFail() }
        var h2: String?
        let tool = LiveSession.parse(Data(#"{"toolCall":{"functionCalls":[{"id":"c1","name":"delegate","args":{"route":"agents","objective":"x"}}]}}"#.utf8), resume: &h2)
        if case .toolCall(let id, let name, _) = tool.first { XCTAssertEqual(id, "c1"); XCTAssertEqual(name, "delegate") } else { XCTFail() }
        let intr = LiveSession.parse(Data(#"{"serverContent":{"interrupted":true}}"#.utf8), resume: &h2)
        XCTAssertEqual(intr.count, 1)
    }
}

final class GeminiParseTests: XCTestCase {
    func testSkipsThoughts() throws {
        let r = try GeminiProvider.parse(Data(#"{"candidates":[{"content":{"parts":[{"text":"hmm","thought":true},{"text":"Hi"}]}}],"usageMetadata":{"promptTokenCount":5,"candidatesTokenCount":2,"thoughtsTokenCount":3}}"#.utf8))
        XCTAssertEqual(r.text, "Hi"); XCTAssertEqual(r.tokensIn, 5); XCTAssertEqual(r.tokensOut, 5)
    }
}

final class BrowserTests: XCTestCase {
    func testNavigationRequiresTheRequestedDestination() throws {
        let requested = try XCTUnwrap(URL(string: "https://www.example.com/search?q=swift"))
        XCTAssertTrue(BrowserReader.confirmsNavigation(requested, activeURL: "https://example.com:443/search?q=swift"))
        for url in ["https://example.com.invalid/search?q=swift", "https://elsewhere.test/example.com/search?q=swift",
                    "https://example.com/search?q=other", "https://example.com/other?q=swift",
                    "http://example.com/search?q=swift", "https://example.com:8443/search?q=swift",
                    "https://user@example.com/search?q=swift", "https://example.com/search?q=swift#other"] {
            XCTAssertFalse(BrowserReader.confirmsNavigation(requested, activeURL: url), url)
        }
    }

    func testPrivateFetchIsRejectedBeforeNetwork() async {
        do {
            _ = try await BrowserReader.fetch(URL(string: "http://127.0.0.1:1/")!)
            XCTFail("loopback fetch must be rejected")
        } catch { }
    }
    func testSSRFGuardAndExtract() {
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://127.0.0.1:8080")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://192.168.1.1")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://172.20.0.1")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://[::1]/")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://[::ffff:127.0.0.1]/")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://100.64.0.1/")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "http://2130706433/")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "https://user:pass@example.com/")!))
        XCTAssertFalse(BrowserReader.allowed(URL(string: "file:///etc/hosts")!))
        XCTAssertTrue(BrowserReader.allowed(URL(string: "https://example.com")!))
        XCTAssertEqual(BrowserReader.publicAddress("8.8.8.8"), true)
        XCTAssertEqual(BrowserReader.publicAddress("::1"), false)
        XCTAssertEqual(BrowserReader.publicAddress("2001:4860:4860::8888"), true)
        XCTAssertEqual(BrowserReader.parseResolverOutput("name: example.test\nip_address: 8.8.8.8\nipv6_address: 2001:4860:4860::8888\n"),
                       ["8.8.8.8", "2001:4860:4860::8888"])
        XCTAssertEqual(BrowserReader.parseResolverOutput("name: example.test\nip_address: 127.0.0.1\n"), ["127.0.0.1"])
        let p = BrowserReader.extract("<html><head><title>T &amp; X</title></head><body><script>evil()</script><p>Hello</p><nav>menu</nav></body></html>", url: "u")
        XCTAssertEqual(p.title, "T & X"); XCTAssertEqual(p.text, "Hello")
    }
}

final class GuideTests: XCTestCase {
    func testUserCompletionDetection() {
        let before = Observation(app: "A", window: "w", elements: [UIElement(id: "1", role: "button", label: "Bold")])
        var after = before
        let step = GuideStep(instruction: "Click Bold", target: "Bold", expect: "selected:bold", finished: false)
        XCTAssertFalse(GuideSession.userCompleted(step: step, before: before, after: after))
        after.elements[0].selected = true
        XCTAssertTrue(GuideSession.userCompleted(step: step, before: before, after: after))
        let unspecified = GuideStep(instruction: "Click Bold", target: "Bold", expect: nil, finished: false)
        XCTAssertFalse(GuideSession.userCompleted(step: unspecified, before: before, after: after))
        let stale = GuideStep(instruction: "Click Bold", target: "Bold", expect: "selected:bold", finished: false)
        XCTAssertFalse(GuideSession.userCompleted(step: stale, before: after, after: after))
    }
}

final class FixedSkillTests: XCTestCase {
    struct NoPlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            XCTFail("planner must not be called for skills"); throw ProviderError.malformed
        }
    }
    func testFixedRunsWithoutPlannerAndStopsOnMissing() async {
        let app = FakeApp()
        let e = ObjectiveEngine(env: app, planner: NoPlanner())
        let r = await e.runFixed([PlanStep(action: "menu", target: "File > New", expect: "window:untitled 2")], app: nil)
        XCTAssertEqual(r.status, .verified); XCTAssertEqual(r.plannerCalls, 0)
        let r2 = await e.runFixed([PlanStep(action: "press", target: "Nope")], app: nil)
        XCTAssertEqual(r2.status, .failed)
        let r3 = await e.runFixed([PlanStep(action: "press", target: "Delete")], app: nil)
        XCTAssertEqual(r3.status, .awaitingApproval, "skills cannot bypass consent")
    }
}

final class CheckpointTests: XCTestCase {
    final class Counting: ReasoningProvider, @unchecked Sendable {
        let name = "c"; var dev = 0
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") { return ModelReply(text: #"{"subtasks":[{"role":"development","objective":"a"},{"role":"verification","objective":"b"}]}"#, tokensIn: 1, tokensOut: 1) }
            if system.contains("verification review") { return ModelReply(text: "ok\nVERDICT: PASS", tokensIn: 1, tokensOut: 1) }
            dev += 1; return ModelReply(text: "done", tokensIn: 1, tokensOut: 1)
        }
    }
    func testResumeSkipsCompletedChildren() async throws {
        let p = tmpPaths(); let tasks = TaskStore(paths: p); let prov = Counting()
        let parent = tasks.create(objective: "o", role: "supervisor", conversation: "c1", resumable: true)
        let cp = Supervisor.Checkpoint(subtasks: [.init(role: "development", objective: "a"), .init(role: "verification", objective: "b")],
                                       completed: 1, prior: "[development] done", prev: nil, workspace: p.root.appendingPathComponent("w").path)
        tasks.update(parent.id) { $0.checkpoint = String(decoding: try! JSONEncoder().encode(cp), as: UTF8.self) }
        await Supervisor(tasks: tasks, provider: prov, memory: MemoryStore(paths: p)).resume(parent.id)
        XCTAssertEqual(prov.dev, 0, "completed development step not repeated")
        XCTAssertEqual(tasks.get(parent.id)?.state, .unverified)
    }
}

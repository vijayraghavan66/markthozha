import XCTest
import ApplicationServices
@testable import ThozhaCore
@testable import ThozhaAX

private final class ToolCancellationLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var checks = 0

    func check() -> Bool {
        lock.lock(); defer { lock.unlock() }
        checks += 1
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    var checkCount: Int {
        lock.lock(); defer { lock.unlock() }
        return checks
    }
}

final class AgentToolsTests: XCTestCase {
    func testBeta2StepExecutorDoesNotPromoteUnverifiedToolResultToSuccess() {
        let r = NativeStepExecutor.mapToolResult(.init(status: .unverified, summary: "Save was not verified."))
        guard case .failure(let failure) = r else { return XCTFail("An unverified action must not become successful executor output") }
        XCTAssertEqual(failure.category, "unverified")
    }

    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("thozha-agent-tools-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempRoot)
        super.tearDown()
    }

    func testArgumentsTolerantCoercion() throws {
        let args = AgentToolArguments([
            "action": "scroll",
            "amount": "5",
            "show_only": "true",
            "replace": 1,
            "empty": "   ",
            "nilStr": "null",
        ])
        XCTAssertEqual(try args.requiredString("action"), "scroll")
        XCTAssertEqual(args.int("amount"), 5)
        XCTAssertEqual(args.bool("show_only"), true)
        XCTAssertEqual(args.bool("replace"), true)
        XCTAssertNil(args.string("empty"))
        XCTAssertNil(args.string("nilStr"))
        XCTAssertEqual(args.unknownKeys(known: ["action", "amount"]), ["empty", "nilStr", "replace", "show_only"])
    }

    func testCallGuardStopsRepeatedFailuresAndNoProgress() {
        let guardBox = AgentToolCallGuard(maxConsecutiveFailures: 2, maxIdenticalSuccessfulNoProgress: 3)
        let args: [String: Any] = ["action": "click", "target": "Save"]
        XCTAssertNil(guardBox.check(tool: "computer", arguments: args))
        guardBox.record(tool: "computer", arguments: args, status: .notFound)
        XCTAssertNil(guardBox.check(tool: "computer", arguments: args))
        guardBox.record(tool: "computer", arguments: args, status: .notFound)
        XCTAssertNotNil(guardBox.check(tool: "computer", arguments: args))

        // Different arguments should not be blocked.
        let otherArgs: [String: Any] = ["action": "click", "target": "Cancel"]
        XCTAssertNil(guardBox.check(tool: "computer", arguments: otherArgs))

        // Three identical ok calls with unchanged observation digest trigger stop.
        for _ in 0..<3 {
            guardBox.record(tool: "computer", arguments: otherArgs, status: .ok, observationDigest: 42)
        }
        XCTAssertNotNil(guardBox.check(tool: "computer", arguments: otherArgs))
    }

    func testObservationBudgetReportsOmittedCount() {
        let raw = (0..<10).map { i in
            (id: "e\(i)", role: "button", label: "Btn \(i)", enabled: true, selected: false, frame: [Double(i), 0, 20, 20], value: Optional<String>.none)
        }
        let budgeted = AgentObservationBudget.budgetedElements(raw, max: 4)
        XCTAssertEqual(budgeted.elements.count, 4)
        XCTAssertEqual(budgeted.omitted, 6)
    }

    func testAnnotationsClassifyReadOnlyAndMutating() {
        XCTAssertTrue(AgentToolAnnotations.forCall(tool: "computer", action: "observe").readOnly)
        XCTAssertTrue(AgentToolAnnotations.forCall(tool: "computer", action: "list_apps").readOnly)
        XCTAssertFalse(AgentToolAnnotations.forCall(tool: "computer", action: "click").readOnly)
        XCTAssertTrue(AgentToolAnnotations.forCall(tool: "computer", action: "quit_app").destructive)
        XCTAssertTrue(AgentToolAnnotations.forCall(tool: "files", action: "read").readOnly)
        XCTAssertFalse(AgentToolAnnotations.forCall(tool: "files", action: "write").readOnly)
    }

    func testFileToolsScopedReadWriteFindAndSymlinkRefusal() throws {
        let policy = FileToolPolicy(roots: [tempRoot])
        let filePath = tempRoot.appendingPathComponent("hello.txt").path

        let w1 = policy.execute(AgentToolArguments(["action": "write", "path": filePath, "text": "hello world"]))
        XCTAssertEqual(w1.status, .ok)
        XCTAssertTrue(w1.verified)

        // Overwrite protection
        let w2 = policy.execute(AgentToolArguments(["action": "write", "path": filePath, "text": "new"]))
        XCTAssertEqual(w2.status, .refused)

        let r1 = policy.execute(AgentToolArguments(["action": "read", "path": filePath]))
        XCTAssertEqual(r1.status, .ok)
        XCTAssertEqual(r1.data["text"] as? String, "hello world")

        let f1 = policy.execute(AgentToolArguments(["action": "find", "query": "hello"]))
        XCTAssertEqual(f1.status, .ok)
        XCTAssertEqual((f1.data["results"] as? [[String: Any]])?.count, 1)

        // Sensitive path and outside scope refused
        let outside = policy.execute(AgentToolArguments(["action": "read", "path": "/etc/hosts"]))
        XCTAssertEqual(outside.status, .refused)

        let secret = policy.execute(AgentToolArguments(["action": "write", "path": tempRoot.appendingPathComponent("api_key.txt").path, "text": "x"]))
        XCTAssertEqual(secret.status, .refused)

        // Symlink refusal
        let linkPath = tempRoot.appendingPathComponent("link.txt").path
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: filePath)
        let sym = policy.execute(AgentToolArguments(["action": "read", "path": linkPath]))
        XCTAssertEqual(sym.status, .refused)
    }

    func testIntentRouterDecodesFilesAndComputerActions() throws {
        let filesJSON = """
        {"route":"computer","reply":"Searching.","objective":"find notes","action":{"name":"files","action":"write","path":"~/Desktop/a.txt","text":"hi","overwrite":true}}
        """
        let filesIntent = try IntentRouter.decode(filesJSON)
        XCTAssertEqual(filesIntent.route, .computer)
        XCTAssertEqual(filesIntent.action?["name"], "files")
        XCTAssertEqual(filesIntent.action?["action"], "write")
        XCTAssertEqual(filesIntent.action?["overwrite"], "true")

        let compJSON = """
        {"route":"chat","reply":"Checking.","objective":"list windows","action":{"name":"computer","action":"list_windows","app":"TextEdit"}}
        """
        let compIntent = try IntentRouter.decode(compJSON)
        XCTAssertEqual(compIntent.route, .computer)
        XCTAssertEqual(compIntent.action?["name"], "computer")
        XCTAssertEqual(compIntent.action?["action"], "list_windows")
        XCTAssertEqual(compIntent.action?["app"], "TextEdit")
    }

    func testContextualNearAndIDResolutionAndTabCountEffect() {
        let obs = Observation(app: "Firefox", window: "Cliq", elements: [
            UIElement(id: "e1", role: "statictext", label: "Dwarakesh", frame: [10, 100, 100, 20]),
            UIElement(id: "e2", role: "button", label: "Close", frame: [120, 100, 24, 24], context: "Dwarakesh"),
            UIElement(id: "e3", role: "statictext", label: "Sarvesh", frame: [10, 160, 100, 20]),
            UIElement(id: "e4", role: "button", label: "Close", frame: [120, 160, 24, 24], context: "Sarvesh"),
        ])
        // Ambiguous without context
        XCTAssertNil(ObjectiveEngine.resolve("button \"Close\"", in: obs))
        // Exact with near context
        XCTAssertEqual(ObjectiveEngine.resolve("button \"Close\" near \"Sarvesh\"", in: obs)?.id, "e4")
        XCTAssertEqual(ObjectiveEngine.resolve("id:e2", in: obs)?.id, "e2")

        // Tab count drop effect
        let before = Observation(app: "Safari", window: "Tabs", elements: [
            UIElement(id: "t1", role: "tab", label: "Tab 1"),
            UIElement(id: "t2", role: "tab", label: "Tab 2"),
            UIElement(id: "t3", role: "tab", label: "Tab 3"),
        ])
        let after = Observation(app: "Safari", window: "Tabs", elements: [
            UIElement(id: "t1", role: "tab", label: "Tab 1"),
        ])
        let eff = ObjectiveEngine.stepEffect(before: before, after: after, step: PlanStep(action: "menu", target: "Window > Close Other Tabs"))
        XCTAssertEqual(eff, "tab count 3→1")
    }

    func testEntityResolverPhoneticAndFuzzyMatching() throws {
        let people = ["Dwarakesh", "Sarvesh", "Meera", "Arun"]
        if case .unique(let hit, _) = EntityResolver.resolveBest(query: "Serviz", candidates: people) {
            XCTAssertEqual(hit, "Sarvesh")
        } else {
            XCTFail("Expected Serviz to resolve to Sarvesh")
        }
        if case .unique(let hit, _) = EntityResolver.resolveBest(query: "Dwarakes", candidates: people) {
            XCTAssertEqual(hit, "Dwarakesh")
        } else {
            XCTFail("Expected Dwarakes to resolve to Dwarakesh")
        }

        let apps = ["Calculator", "Safari", "TextEdit", "Visual Studio Code"]
        if case .unique(let hit, _) = EntityResolver.resolveBest(query: "Calculater", candidates: apps) {
            XCTAssertEqual(hit, "Calculator")
        } else {
            XCTFail("Expected Calculater to resolve to Calculator")
        }
        if case .unique(let hit, _) = EntityResolver.resolveBest(query: "Visual Studio Coat", candidates: apps) {
            XCTAssertEqual(hit, "Visual Studio Code")
        } else {
            XCTFail("Expected Visual Studio Coat to resolve to Visual Studio Code")
        }

        let titles = ["Love Bite Official Trailer", "Cooking Pasta", "Jazz Playlist"]
        if case .unique(let hit, _) = EntityResolver.resolveBest(query: "Love Byte Trailer", candidates: titles, threshold: 0.65) {
            XCTAssertEqual(hit, "Love Bite Official Trailer")
        } else {
            XCTFail("Expected Love Byte Trailer to resolve to Love Bite Official Trailer")
        }

        // Ambiguous candidates must not silently guess
        let closePairs = ["Alex Carter", "Alex Cooper"]
        if case .ambiguous(let alts) = EntityResolver.resolveBest(query: "Alex C", candidates: closePairs) {
            XCTAssertEqual(Set(alts), Set(closePairs))
        } else {
            XCTFail("Expected ambiguous result for Alex C")
        }

        // Contextual ASR-garbled resolution + wait action validation
        let obs = Observation(app: "Firefox", window: "Cliq", elements: [
            UIElement(id: "e1", role: "statictext", label: "Dwarakesh", frame: [10, 100, 100, 20]),
            UIElement(id: "e2", role: "button", label: "Close", frame: [120, 100, 24, 24], context: "Dwarakesh"),
            UIElement(id: "e3", role: "statictext", label: "Sarvesh", frame: [10, 160, 100, 20]),
            UIElement(id: "e4", role: "button", label: "Close", frame: [120, 160, 24, 24], context: "Sarvesh"),
        ])
        XCTAssertEqual(ObjectiveEngine.resolve("button \"Close\" near \"Serviz\"", in: obs)?.id, "e4")
        XCTAssertEqual(ObjectiveEngine.resolve("Close (Sarvesh)", in: obs)?.id, "e4")

        let msgObs = Observation(app: "Firefox", window: "Cliq Fixture - Priya", elements: [
            UIElement(id: "chat-Arun", role: "button", label: "Arun", selected: false, frame: [20, 80, 140, 28], context: "Arun"),
            UIElement(id: "close-Arun", role: "button", label: "Close", frame: [170, 80, 24, 24], context: "Arun"),
            UIElement(id: "chat-Meera", role: "button", label: "Meera", selected: false, frame: [20, 120, 140, 28], context: "Meera"),
            UIElement(id: "close-Meera", role: "button", label: "Close", frame: [170, 120, 24, 24], context: "Meera"),
        ])
        XCTAssertEqual(ObjectiveEngine.resolve("button \"Close\" near \"Meera\"", in: msgObs)?.id, "close-Meera")
        XCTAssertTrue(obs.has("statictext “Sarvesh”"))
        XCTAssertTrue(obs.has("button \"Close\""))
        XCTAssertNoThrow(try PlanValidator.validate(Plan(steps: [PlanStep(action: "wait", target: "", text: "2")])))
    }

    func testRateLimitClassificationPerModelFallbackAndAddressedSpeechGate() {
        // 1. RPM vs TPM vs Daily classification + Retry-After parsing
        let rpm = ProviderHealth.classify429(headers: ["Retry-After": "12"], body: Data(#"{"error":{"message":"Requests per minute limit exceeded"}}"#.utf8))
        XCTAssertEqual(rpm.kind, .rpm)
        XCTAssertEqual(rpm.retryAfter, 12)

        let tpm = ProviderHealth.classify429(headers: ["retry-after-ms": "2500"], body: Data(#"{"error":{"message":"Tokens per minute (TPM) exceeded"}}"#.utf8))
        XCTAssertEqual(tpm.kind, .tpm)
        XCTAssertEqual(tpm.retryAfter, 2.5)

        let daily = ProviderHealth.classify429(headers: [:], body: Data(#"{"error":{"message":"Daily quota exhausted (requests per day)"}}"#.utf8))
        XCTAssertEqual(daily.kind, .daily)

        // 2. Per-model availability & compatible fallback ladder
        let health = ProviderHealth()
        let primaryKey = ProviderHealth.healthKey(provider: "Gemini", model: "gemini-3.5-flash-lite")
        health.recordRateLimit(primaryKey, kind: .daily, retryAfter: 3600, detail: "daily", latencyMs: 100, retry: false)
        let models = GeminiProvider.modelCandidates(primary: "gemini-3.5-flash-lite", allowFallback: true)
        XCTAssertTrue(models.count >= 2)
        let avail = health.availability(provider: "Gemini", models: models)
        XCTAssertTrue(avail.available)
        XCTAssertNotEqual(avail.healthyModel, "gemini-3.5-flash-lite")

        let noFallback = health.availability(provider: "Gemini", models: GeminiProvider.modelCandidates(primary: "gemini-3.5-flash-lite", allowFallback: false))
        XCTAssertFalse(noFallback.available)
        XCTAssertEqual(noFallback.kind, .daily)

        // 3. Addressed speech gate & stay-quiet detection
        var gate = AddressedSpeechGate(attentionWindowSeconds: 20)
        XCTAssertFalse(gate.shouldAcceptTurn(transcript: "Are you coming for lunch?", mode: .wakeWord, assistantName: "Thozha"))
        XCTAssertTrue(gate.shouldAcceptTurn(transcript: "Hey Thozha open Safari", mode: .wakeWord, assistantName: "Thozha"))
        // Follow-up within attention window works without repeating wake word
        XCTAssertTrue(gate.shouldAcceptTurn(transcript: "open YouTube", mode: .wakeWord, assistantName: "Thozha"))
        gate.closeAttentionWindow()
        XCTAssertTrue(gate.shouldAcceptTurn(transcript: "Hey Thoza check mail", mode: .wakeWord, assistantName: "Thozha"))

        XCTAssertTrue(AddressedSpeechGate.isStayQuietCommand("stay quiet"))
        XCTAssertTrue(AddressedSpeechGate.isStayQuietCommand("Thozha stop listening"))
        XCTAssertFalse(AddressedSpeechGate.isStayQuietCommand("Ravi stay quiet", assistantName: "Thozha"))
        XCTAssertTrue(AddressedSpeechGate.isStayQuietCommand("hey தோழா அமைதியா இரு", assistantName: "Thozha"))
        XCTAssertTrue(AddressedSpeechGate.isStayQuietCommand("summa iru"))
        XCTAssertTrue(AddressedSpeechGate.isStayQuietCommand("Hey Thozha, kekaadhe", assistantName: "Thozha"))
        XCTAssertFalse(AddressedSpeechGate.isStayQuietCommand("the library was quiet today"))
        XCTAssertEqual(LiveSession.pauseListeningTool["name"] as? String, "pause_listening")
    }

    func testWakeWordAndPushToTalkAuthorizeEveryLiveToolAtDispatchBoundary() {
        var gate = AddressedSpeechGate(attentionWindowSeconds: 20)
        let now = Date(timeIntervalSince1970: 100)
        let actionTools = ["delegate", "computer", "browser", "click_control", "files", "coding_agent", "remember"]
        for tool in actionTools {
            XCTAssertFalse(gate.shouldAuthorizeToolCall(name: tool, transcript: "Are you using the calculator?",
                                                        mode: .wakeWord, assistantName: "Thozha",
                                                        pushToTalkActive: false, now: now), "ambient speech must not authorize \(tool)")
            XCTAssertFalse(gate.shouldAuthorizeToolCall(name: tool, transcript: "",
                                                        mode: .wakeWord, assistantName: "Thozha",
                                                        pushToTalkActive: false, now: now), "missing transcript must fail closed for \(tool)")
            XCTAssertTrue(gate.shouldAuthorizeToolCall(name: tool, transcript: "Hey Thozha open Calculator",
                                                       mode: .wakeWord, assistantName: "Thozha",
                                                       pushToTalkActive: false, now: now), "addressed request should authorize \(tool)")
        }
        // A previous addressed turn's follow-up window is conversational only;
        // it does not authorize a fresh tool call without a wake word.
        XCTAssertTrue(gate.shouldAcceptTurn(transcript: "open Notes", mode: .wakeWord,
                                           assistantName: "Thozha", now: now.addingTimeInterval(1)))
        XCTAssertFalse(gate.shouldAuthorizeToolCall(name: "computer", transcript: "open Notes",
                                                    mode: .wakeWord, assistantName: "Thozha",
                                                    pushToTalkActive: false, now: now.addingTimeInterval(1)))
        XCTAssertFalse(gate.shouldAuthorizeToolCall(name: "pause_listening", transcript: "Ravi stop listening",
                                                    mode: .wakeWord, assistantName: "Thozha",
                                                    pushToTalkActive: false, now: now))
        XCTAssertTrue(gate.shouldAuthorizeToolCall(name: "pause_listening", transcript: "Hey Thozha stop listening",
                                                   mode: .wakeWord, assistantName: "Thozha",
                                                   pushToTalkActive: false, now: now))
        XCTAssertTrue(gate.shouldPauseListening(transcript: "stop listening", mode: .continuous,
                                                assistantName: "Thozha", pushToTalkActive: false, now: now))
        XCTAssertFalse(gate.shouldPauseListening(transcript: "stop listening", mode: .pushToTalk,
                                                 assistantName: "Thozha", pushToTalkActive: false, now: now))

        XCTAssertFalse(gate.shouldAuthorizeToolCall(name: "computer", transcript: "open Calculator",
                                                    mode: .pushToTalk, assistantName: "Thozha",
                                                    pushToTalkActive: false, now: now))
        XCTAssertTrue(gate.shouldAuthorizeToolCall(name: "computer", transcript: "open Calculator",
                                                   mode: .pushToTalk, assistantName: "Thozha",
                                                   pushToTalkActive: false, pushToTalkTurnAuthorized: true, now: now),
                      "a captured PTT turn remains authorized after key-up")
        XCTAssertTrue(gate.shouldAuthorizeToolCall(name: "computer", transcript: "open Calculator",
                                                   mode: .pushToTalk, assistantName: "Thozha",
                                                   pushToTalkActive: true, now: now))
    }

    func testPushToTalkTurnAuthorizationSurvivesReleaseAndExpires() {
        let now = Date(timeIntervalSince1970: 100)
        var turn = VoiceTurnAuthorization()
        turn.beginPushToTalk(now: now)
        turn.appendTranscript("open Calculator")
        XCTAssertEqual(turn.transcript, "open Calculator")
        XCTAssertTrue(turn.pushToTalkAuthorized(now: now.addingTimeInterval(3)))
        turn.interrupt(keepPushToTalk: turn.pushToTalkAuthorized(now: now.addingTimeInterval(3)),
                       now: now.addingTimeInterval(3))
        XCTAssertTrue(turn.transcript.isEmpty)
        XCTAssertTrue(turn.pushToTalkAuthorized(now: now.addingTimeInterval(4)),
                      "barge-in during the same captured PTT turn must retain authorization")
        XCTAssertFalse(turn.pushToTalkAuthorized(now: now.addingTimeInterval(94)))
        turn.finish()
        XCTAssertFalse(turn.pushToTalkAuthorized(now: now.addingTimeInterval(4)))
        XCTAssertTrue(turn.transcript.isEmpty)
    }

    func testWakeWordTranscriptSnapshotSurvivesMultipleToolsUntilTurnComplete() {
        var turn = VoiceTurnAuthorization()
        turn.appendTranscript("Hey Thozha open Notes")
        let capturedTranscript = turn.transcript
        var gate = AddressedSpeechGate()
        for tool in ["computer", "files"] {
            XCTAssertTrue(gate.shouldAuthorizeToolCall(name: tool, transcript: capturedTranscript,
                                                       mode: .wakeWord, assistantName: "Thozha",
                                                       pushToTalkActive: false))
        }
        turn.finish()
        XCTAssertFalse(gate.shouldAuthorizeToolCall(name: "computer", transcript: turn.transcript,
                                                    mode: .wakeWord, assistantName: "Thozha",
                                                    pushToTalkActive: false))
    }

    func testComputerTypeRequiresAChangedTargetFieldAndClickFallbackNeverRepeatsAcceptedPress() {
        let target = UIElement(id: "before", role: "textfield", label: "Title", value: "")
        let before = Observation(app: "Fixture", window: "Fixture", elements: [
            target, UIElement(id: "other", role: "textfield", label: "Other", value: "Hello")
        ])
        let unchanged = Observation(app: "Fixture", window: "Fixture", elements: [
            UIElement(id: "after", role: "textfield", label: "Title", value: ""),
            UIElement(id: "other", role: "textfield", label: "Other", value: "Hello")
        ])
        XCTAssertFalse(ComputerToolService.typeTransitionVerified(before: before, after: unchanged, target: target,
                                                                  focusBefore: nil, focusAfter: nil, text: "Hello"))
        let changed = Observation(app: "Fixture", window: "Fixture", elements: [
            UIElement(id: "after", role: "textfield", label: "Title", value: "Hello"),
            UIElement(id: "other", role: "textfield", label: "Other", value: "Hello")
        ])
        XCTAssertTrue(ComputerToolService.typeTransitionVerified(before: before, after: changed, target: target,
                                                                 focusBefore: nil, focusAfter: nil, text: "Hello"))
        XCTAssertFalse(ComputerToolService.shouldTryPointerFallback(afterAXPressAccepted: true))
        XCTAssertTrue(ComputerToolService.shouldTryPointerFallback(afterAXPressAccepted: false))

        let blankNativeField = Observation(app: "Fixture", window: "Fixture", elements: [
            UIElement(id: "blank-before", role: "textarea", label: "Note", value: nil)
        ])
        let filledNativeField = Observation(app: "Fixture", window: "Fixture", elements: [
            UIElement(id: "blank-after", role: "textarea", label: "Note", value: "New text")
        ])
        let blankTarget = blankNativeField.elements[0]
        XCTAssertTrue(ComputerToolService.typeTransitionVerified(before: blankNativeField, after: filledNativeField,
                                                                 target: blankTarget, focusBefore: nil, focusAfter: nil,
                                                                 text: "New text"), "nil AXValue for a blank field must be treated as empty")
    }

    func testClickOutcomeFingerprintDetectsLocalEditFieldDisplayChange() {
        var before = DesktopClick.State()
        before.values = DesktopClick.valueDigest(["edit field\u{0}684"])
        var after = DesktopClick.State()
        after.values = DesktopClick.valueDigest(["edit field\u{0}0"])
        XCTAssertEqual(DesktopClick.effect(before, after), "content changed")
        XCTAssertNotEqual(before.values, after.values)
    }

    func testSaveMenuRecognitionIsBoundedToSaveLeafItems() {
        XCTAssertTrue(ComputerToolService.isSaveMenuPath("Save"))
        XCTAssertTrue(ComputerToolService.isSaveMenuPath("Save…"))
        XCTAssertTrue(ComputerToolService.isSaveMenuPath("Save..."))
        XCTAssertFalse(ComputerToolService.isSaveMenuPath("Save As…"))
        XCTAssertFalse(ComputerToolService.isSaveMenuPath("Save Link As…"))
    }

    func testComputerWaitStopsPromptlyWhenCancelledAfterStarting() async {
        let cancellation = ToolCancellationLatch()
        let service = ComputerToolService(isCancelled: { cancellation.check() })
        let startedAt = Date()
        let pending = Task {
            await service.execute(AgentToolArguments(["action": "wait", "seconds": 5]))
        }
        for _ in 0..<50 where cancellation.checkCount < 2 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertGreaterThanOrEqual(cancellation.checkCount, 2, "wait must enter its cancellable interval loop")
        cancellation.cancel()
        let result = await pending.value
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 1.0)
    }

    func testAXReferenceCacheInterleavingRejectsStaleTargetInsteadOfReturningAnotherObservation() {
        let cache = AXRefCache()
        let appElement = AXUIElementCreateApplication(pid_t(getpid()))
        cache.set(["observation-a:button": appElement], menuRoot: appElement, appPID: 4242)
        XCTAssertNotNil(cache.ref("observation-a:button", appPID: 4242))
        cache.set(["observation-b:button": appElement], menuRoot: appElement, appPID: 4242)
        XCTAssertNil(cache.ref("observation-a:button", appPID: 4242), "interleaving must fail closed for stale observation IDs")
        XCTAssertNotNil(cache.ref("observation-b:button", appPID: 4242))
        XCTAssertNil(cache.ref("observation-b:button", appPID: 4243), "references must stay bound to their observed process")
    }
}

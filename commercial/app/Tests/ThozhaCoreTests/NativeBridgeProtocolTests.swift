import Foundation
import XCTest
@testable import ThozhaCore

final class NativeBridgeProtocolTests: XCTestCase {
    private final class PairingState: @unchecked Sendable {
        private let lock = NSLock(); private var value = false
        func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
        func set(_ newValue: Bool) { lock.lock(); value = newValue; lock.unlock() }
    }
    private func request(_ method: String, _ payload: [String: Any] = [:], id: String = "r1", version: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "id": id, "method": method, "payload": payload])
    }
    private func response(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func errorCode(_ object: [String: Any]) -> String? { (object["error"] as? [String: Any])?["code"] as? String }

    func testRejectsUnknownMethodsExtraFieldsAndWrongVersions() throws {
        let handler = NativeBridgeProtocol()
        XCTAssertEqual(errorCode(try response(handler.handle(request("shell")))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", ["secret": "x"])))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", version: 2)))), "invalid_request")
    }

    func testPairingRequiresExplicitProviderApprovalAndUnpairRevokes() throws {
        let state = PairingState()
        let handler = NativeBridgeProtocol(pairingVerifier: { code in
            guard code == "approved-code" else { return false }
            state.set(true); return true
        }, pairedState: { state.get() }, unpair: { state.set(false) }, operation: { _ in ["ok": .string("executed")] })
        let status = try XCTUnwrap(try response(handler.handle(request("status")))["result"] as? [String: Any])
        XCTAssertEqual(status["paired"] as? Bool, false)
        XCTAssertEqual(errorCode(try response(handler.handle(request("pair", ["code": "wrong-code"])))), "pairing_rejected")
        XCTAssertEqual(errorCode(try response(handler.handle(request("listTabs")))), "not_paired")
        _ = handler.handle(try request("pair", ["code": "approved-code"]))
        XCTAssertEqual((try response(handler.handle(request("listTabs")))["result"] as? [String: Any])?["ok"] as? String, "executed")
        _ = handler.handle(try request("unpair"))
        XCTAssertEqual(errorCode(try response(handler.handle(request("listTabs")))), "not_paired")
    }

    func testReplyAlwaysEchoesRequestID() throws {
        let handler = NativeBridgeProtocol()
        let reply = try response(handler.handle(request("status", id: "correlation-9")))
        XCTAssertEqual(reply["id"] as? String, "correlation-9")
        XCTAssertEqual(reply["version"] as? Int, 1)
    }

    func testPollAndCompleteAllowBoundedNestedJSON() throws {
        let handler = NativeBridgeProtocol(pairedState: { true }, operation: { request in
            if request.method == "poll" {
                return ["command": .object(["taskId": .string("t"), "commandId": .string("c"),
                                            "method": .string("observe"), "payload": .object(["tabId": .number(7)])])]
            }
            return ["completed": .bool(true)]
        })
        let poll = try response(handler.handle(request("poll")))
        XCTAssertEqual(((poll["result"] as? [String: Any])?["command"] as? [String: Any])?["commandId"] as? String, "c")
        let complete = try request("complete", ["taskId": "t", "commandId": "c", "ok": true, "result": ["ok": true, "detail": ["count": 2]]])
        XCTAssertEqual(((try response(handler.handle(complete))["result"] as? [String: Any])?["completed"] as? Bool), true)
        let remoteError = try request("complete", ["taskId": "t", "commandId": "c", "ok": false, "error": ["code": "stale_target"]])
        XCTAssertEqual(((try response(handler.handle(remoteError))["result"] as? [String: Any])?["completed"] as? Bool), true)
        let oversized = try request("complete", ["taskId": "t", "commandId": "c", "ok": true, "result": String(repeating: "x", count: 20_000)])
        XCTAssertEqual(errorCode(try response(handler.handle(oversized))), "invalid_request")
    }

    func testChromeTabIDsRemainNumericAndRejectBooleanIDs() throws {
        let state = PairingState(); state.set(true)
        let handler = NativeBridgeProtocol(pairedState: { state.get() }, operation: { request in
            guard let id = request.payload["tabId"] as? NSNumber else { return nil }
            return ["tabId": .number(id.doubleValue)]
        })
        let good = try request("observe", ["tabId": 42, "query": "Save"])
        XCTAssertEqual(((try response(handler.handle(good))["result"] as? [String: Any])?["tabId"] as? NSNumber)?.intValue, 42)
        let boolean = try request("observe", ["tabId": true])
        XCTAssertEqual(errorCode(try response(handler.handle(boolean))), "invalid_request")
    }

    func testObserveAndActRequireCurrentTabAndDocumentToken() throws {
        let state = PairingState(); state.set(true)
        let handler = NativeBridgeProtocol(pairedState: { state.get() }, operation: { _ in ["accepted": .bool(true)] })
        let observe = try request("observe", ["tabId": 5, "query": "Save"])
        XCTAssertEqual(((try response(handler.handle(observe))["result"] as? [String: Any])?["accepted"] as? Bool), true)
        XCTAssertEqual(((try response(handler.handle(request("observe", ["query": "Save"]))) ["result"] as? [String: Any])?["accepted"] as? Bool), true)
        let action = ["tabId": 5, "documentToken": "doc-1", "action": ["action": "click", "targetId": "d12"]] as [String: Any]
        XCTAssertEqual(((try response(handler.handle(request("act", action)))["result"] as? [String: Any])?["accepted"] as? Bool), true)
        var missingToken = action; missingToken.removeValue(forKey: "documentToken")
        XCTAssertEqual(errorCode(try response(handler.handle(request("act", missingToken)))), "invalid_request")
    }
}

final class BrowserCommandBrokerTests: XCTestCase {
    func testPollCorrelatesStructuredObservationAndRejectsLateReplies() async throws {
        let broker = BrowserCommandBroker()
        let taskID = "task-browser-1"
        let work = Task { try await broker.perform(taskID: taskID, method: "observe", payload: ["query": .string("Save")]) }
        var commandEnvelope = broker.poll()
        for _ in 0..<100 where commandEnvelope["idle"] != nil {
            try await Task.sleep(for: .milliseconds(1)); commandEnvelope = broker.poll()
        }
        let command: NativeBridgeJSON
        if case .object(let value)? = commandEnvelope["command"] { command = .object(value) }
        else {
            // The first poll above may have taken the command; this is a test
            // helper guard rather than silently accepting an idle response.
            XCTFail("Expected a command")
            return
        }
        guard case .object(let values) = command,
              case .string(let commandID)? = values["commandId"] else { return XCTFail("Malformed command") }
        XCTAssertEqual(values["taskId"], .string(taskID))
        XCTAssertEqual(values["method"], .string("observe"))
        let result: NativeBridgeJSON = .object(["title": .string("Fixture"), "elements": .array([.object(["id": .string("d0")])])])
        XCTAssertTrue(broker.complete(taskID: taskID, commandID: commandID, result: result))
        let actual = try await work.value
        XCTAssertEqual(actual, result)
        XCTAssertFalse(broker.complete(taskID: taskID, commandID: commandID, result: result))
    }

    func testTaskCancellationCompletesPendingCommand() async {
        let broker = BrowserCommandBroker()
        let work = Task { try await broker.perform(taskID: "cancel-me", method: "act", payload: ["value": .string("x")]) }
        broker.cancel(taskID: "cancel-me")
        do { _ = try await work.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        catch { XCTFail("Unexpected error: \(error)") }
        guard case .object(let command)? = broker.poll()["command"],
              case .string("cancel")? = command["method"] else { return XCTFail("Expected browser worker cancellation") }
    }

    func testCommandTimeoutQueuesWorkerCancellation() async {
        let broker = BrowserCommandBroker(commandTimeout: .milliseconds(10))
        do {
            _ = try await broker.perform(taskID: "timeout-me", method: "observe", payload: [:])
            XCTFail("Expected command timeout")
        } catch let error as BrowserCommandBroker.BrokerError {
            if case .timeout = error {} else { XCTFail("Unexpected broker error: \(error)") }
        } catch { XCTFail("Unexpected error: \(error)") }
        var envelope = broker.poll()
        for _ in 0..<20 where envelope["command"] == nil {
            try? await Task.sleep(for: .milliseconds(1)); envelope = broker.poll()
        }
        guard case .object(let command)? = envelope["command"], case .string("cancel")? = command["method"] else {
            return XCTFail("Timed out command did not cancel its browser worker")
        }
    }

    func testConnectionFreshnessOutlastsBoundedSingleBrowserAction() {
        let broker = BrowserCommandBroker()
        XCTAssertFalse(broker.connected)
        _ = broker.poll()
        let now = Date()
        XCTAssertTrue(broker.isConnected(at: now.addingTimeInterval(20)))
        XCTAssertFalse(broker.isConnected(at: now.addingTimeInterval(36)))
    }
}

final class BrowserExtensionEnvironmentTests: XCTestCase {
    struct FixturePlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            Plan(steps: [PlanStep(action: "press", target: "Continue", expect: "value:Done")], completion: "value:Done")
        }
    }
    func testSharedObjectiveEnvironmentUsesObservedTabAndDocumentIdentity() async throws {
        let broker = BrowserCommandBroker()
        let env = BrowserExtensionEnvironment(broker: broker, taskID: "task-browser-2")
        let observing = Task { try await env.observe(app: nil) }
        let observe = try await nextCommand(broker)
        XCTAssertEqual(observe.method, "observe")
        let page: NativeBridgeJSON = .object([
            "title": .string("Disposable page"), "url": .string("https://example.invalid/"),
            "documentToken": .string("doc-1"), "tabId": .number(42), "text": .string("Ready"),
            "elements": .array([.object(["id": .string("d0"), "role": .string("button"),
                                          "label": .string("Continue"), "disabled": .bool(false),
                                          "bounds": .object(["x": .number(1), "y": .number(2), "width": .number(30), "height": .number(12)])])])
        ])
        XCTAssertTrue(broker.complete(taskID: observe.taskID, commandID: observe.commandID, result: page))
        let observation = try await observing.value
        XCTAssertEqual(observation.window, "Disposable page")
        XCTAssertTrue(observation.has("value:Ready"))
        let target = try XCTUnwrap(observation.elements.first { $0.id == "d0" })
        let acting = Task { try await env.perform(PlanStep(action: "press", target: "Continue"), on: target, in: observation) }
        let act = try await nextCommand(broker)
        XCTAssertEqual(act.method, "act")
        guard case .number(42)? = act.payload["tabId"], case .string("doc-1")? = act.payload["documentToken"] else {
            return XCTFail("Action did not retain the observed tab and document")
        }
        XCTAssertTrue(broker.complete(taskID: act.taskID, commandID: act.commandID,
                                      result: .object(["dispatched": .bool(true), "stateChanged": .bool(false)])))
        let accepted = try await acting.value
        XCTAssertTrue(accepted)
        let scrolling = Task { try await env.perform(PlanStep(action: "scroll", target: "", text: "down"), on: nil, in: observation) }
        let scroll = try await nextCommand(broker)
        guard case .object(let scrollAction)? = scroll.payload["action"],
              case .string("__page__")? = scrollAction["targetId"] else { return XCTFail("Expected page-scoped scroll target") }
        XCTAssertTrue(broker.complete(taskID: scroll.taskID, commandID: scroll.commandID,
                                      result: .object(["dispatched": .bool(true), "stateChanged": .bool(true)])))
        let scrolled = try await scrolling.value
        XCTAssertTrue(scrolled)
    }

    func testNavigateUsesTheObservedTabWithoutAControlTarget() async throws {
        let broker = BrowserCommandBroker(), env = BrowserExtensionEnvironment(broker: broker, taskID: "task-nav")
        let observing = Task { try await env.observe(app: nil) }
        let initial = try await nextCommand(broker)
        XCTAssertTrue(broker.complete(taskID: initial.taskID, commandID: initial.commandID,
                                      result: .object(["title": .string("A"), "url": .string("https://example.invalid/"),
                                                       "documentToken": .string("doc"), "tabId": .number(7),
                                                       "text": .string("A"), "elements": .array([])])))
        let observation = try await observing.value
        let navigation = Task { try await env.perform(PlanStep(action: "navigate", target: "https://example.invalid/next"), on: nil, in: observation) }
        let command = try await nextCommand(broker)
        XCTAssertEqual(command.method, "navigate")
        XCTAssertEqual(command.payload["tabId"], .number(7))
        XCTAssertEqual(command.payload["url"], .string("https://example.invalid/next"))
        XCTAssertTrue(broker.complete(taskID: command.taskID, commandID: command.commandID,
                                      result: .object(["dispatched": .bool(true), "confirmed": .bool(true)])))
        let accepted = try await navigation.value
        XCTAssertTrue(accepted)
    }

    func testObjectiveEngineVerifiesAChangeThroughTheBrowserAdapter() async throws {
        let broker = BrowserCommandBroker(), taskID = "task-browser-verified"
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: taskID)
        let engine = ObjectiveEngine(env: environment, planner: FixturePlanner())
        let worker = Task {
            var changed = false
            while !Task.isCancelled {
                let envelope = broker.poll()
                guard case .object(let command)? = envelope["command"],
                      case .string(let id)? = command["commandId"],
                      case .string(let method)? = command["method"] else {
                    try await Task.sleep(for: .milliseconds(2)); continue
                }
                if method == "observe" {
                    let text = changed ? "Done" : "Ready"
                    let page: NativeBridgeJSON = .object([
                        "title": .string("Fixture"), "url": .string("https://example.invalid/"),
                        "documentToken": .string("doc-1"), "tabId": .number(42), "text": .string(text),
                        "elements": .array([.object(["id": .string("d0"), "role": .string("button"), "label": .string("Continue"), "disabled": .bool(false)])])
                    ])
                    _ = broker.complete(taskID: taskID, commandID: id, result: page)
                } else if method == "act" {
                    changed = true
                    _ = broker.complete(taskID: taskID, commandID: id, result: .object(["dispatched": .bool(true), "stateChanged": .bool(true)]))
                } else { XCTFail("Unexpected browser command: \(method)") }
            }
        }
        let result = await engine.run(objective: "Continue", app: "Chrome", context: "")
        worker.cancel()
        XCTAssertEqual(result.status, .verified)
    }

    private func nextCommand(_ broker: BrowserCommandBroker) async throws -> (taskID: String, commandID: String, method: String, payload: [String: NativeBridgeJSON]) {
        for _ in 0..<100 {
            if case .object(let command)? = broker.poll()["command"],
               case .string(let task)? = command["taskId"], case .string(let commandID)? = command["commandId"],
               case .string(let method)? = command["method"], case .object(let payload)? = command["payload"] {
                return (task, commandID, method, payload)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw BrowserCommandBroker.BrokerError.timeout
    }
}

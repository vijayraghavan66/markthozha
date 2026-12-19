import Foundation
import XCTest
@testable import ThozhaCore

final class NativeBridgeProtocolTests: XCTestCase {
    private final class PairingState: @unchecked Sendable {
        private let lock = NSLock(); private var clients = Set<String>()
        func contains(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return clients.contains(id) }
        func set(_ id: String, _ paired: Bool) { lock.lock(); if paired { clients.insert(id) } else { clients.remove(id) }; lock.unlock() }
    }
    private let clientA = "0123456789abcdef0123456789abcdef"
    private let clientB = "fedcba9876543210fedcba9876543210"
    private func request(_ method: String, _ payload: [String: Any] = [:], id: String = "r1", version: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["version": version, "id": id, "method": method, "payload": payload])
    }
    private func response(_ data: Data) throws -> [String: Any] { try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any]) }
    private func errorCode(_ object: [String: Any]) -> String? { (object["error"] as? [String: Any])?["code"] as? String }

    func testRejectsUnknownMethodsExtraFieldsWrongVersionsAndMissingClientID() throws {
        let handler = NativeBridgeProtocol()
        XCTAssertEqual(errorCode(try response(handler.handle(request("shell")))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", ["clientID": clientA, "secret": "x"])))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", ["clientID": clientA], version: 2)))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status")))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("hello")))), "invalid_request")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", ["clientID": "not-an-extension-id"])))), "invalid_request")
    }

    func testPairingAndStatusAreIsolatedByStableClientID() throws {
        let state = PairingState()
        let handler = NativeBridgeProtocol(pairingVerifier: { client, code in
            guard code == "approved-code" else { return false }; state.set(client, true); return true
        }, pairedState: { state.contains($0) }, unpair: { state.set($0, false) }, operation: { request in
            ["clientID": .string(request.clientID)]
        })
        XCTAssertEqual((try response(handler.handle(request("pair", ["clientID": clientA, "code": "wrongwrong"]))) ["error"] as? [String: Any])?["code"] as? String, "pairing_rejected")
        _ = handler.handle(try request("pair", ["clientID": clientA, "code": "approved-code"]))
        XCTAssertEqual(((try response(handler.handle(request("status", ["clientID": clientA])))["result"] as? [String: Any])?["paired"] as? Bool), true)
        XCTAssertEqual(((try response(handler.handle(request("status", ["clientID": clientB])))["result"] as? [String: Any])?["paired"] as? Bool), false)
        XCTAssertEqual(errorCode(try response(handler.handle(request("poll", ["clientID": clientB])))), "not_paired")
        _ = handler.handle(try request("unpair", ["clientID": clientA]))
        XCTAssertEqual(errorCode(try response(handler.handle(request("poll", ["clientID": clientA])))), "not_paired")
    }

    func testStatusConfirmsValidatedLoadedExtensionVersion() throws {
        let state = PairingState(); state.set(clientA, true)
        let handler = NativeBridgeProtocol(pairedState: { state.contains($0) })
        let reply = try response(handler.handle(request("status", ["clientID": clientA, "extensionVersion": "0.1.5"])))
        XCTAssertEqual((reply["result"] as? [String: Any])?["extensionVersion"] as? String, "0.1.5")
        XCTAssertEqual(errorCode(try response(handler.handle(request("status", ["clientID": clientA, "extensionVersion": "invalid"])))), "invalid_request")
    }

    func testReplyEchoesIDAndClientScopedOperations() throws {
        let state = PairingState(); state.set(clientA, true)
        let handler = NativeBridgeProtocol(pairedState: { state.contains($0) }, operation: { request in
            ["clientID": .string(request.clientID), "accepted": .bool(true)]
        })
        let reply = try response(handler.handle(request("status", ["clientID": clientA], id: "correlation-9")))
        XCTAssertEqual(reply["id"] as? String, "correlation-9")
        let tabs = try response(handler.handle(request("listTabs", ["clientID": clientA])))
        XCTAssertEqual((tabs["result"] as? [String: Any])?["clientID"] as? String, clientA)
        XCTAssertEqual(errorCode(try response(handler.handle(request("listTabs", ["clientID": clientB])))), "not_paired")
    }

    func testPollCompleteAndNestedActSchema() throws {
        let state = PairingState(); state.set(clientA, true)
        let handler = NativeBridgeProtocol(pairedState: { state.contains($0) }, operation: { request in
            if request.method == "poll" {
                return ["command": .object(["taskId": .string("t"), "commandId": .string("c"), "method": .string("observe"),
                                             "payload": .object(["tabId": .number(7), "query": .string("Save")])])]
            }
            return ["completed": .bool(true)]
        })
        let poll = try response(handler.handle(request("poll", ["clientID": clientA])))
        XCTAssertEqual(((poll["result"] as? [String: Any])?["command"] as? [String: Any])?["commandId"] as? String, "c")
        let act: [String: Any] = ["clientID": clientA, "tabId": 5, "documentToken": "doc-1", "observationToken": "obs-1",
                                 "action": ["action": "click", "targetId": "d12", "targetRole": "button", "targetLabel": "Continue"]]
        XCTAssertEqual(((try response(handler.handle(request("act", act)))["result"] as? [String: Any])?["completed"] as? Bool), true)
        var missingToken = act; missingToken.removeValue(forKey: "documentToken")
        XCTAssertEqual(errorCode(try response(handler.handle(request("act", missingToken)))), "invalid_request")
        let complete = try request("complete", ["clientID": clientA, "taskId": "t", "commandId": "c", "ok": false, "error": ["code": "stale_target"]])
        XCTAssertEqual(((try response(handler.handle(complete))["result"] as? [String: Any])?["completed"] as? Bool), true)
    }

    func testOwnerAcceptanceSubmissionUsesSeparateTokenAndFixtureOriginAllowlist() throws {
        let acceptanceID = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let token = String(repeating: "b", count: 64)
        let handler = NativeBridgeProtocol(
            acceptanceVerifier: { $0 == acceptanceID && $1 == token },
            operation: { request in
                request.method == "acceptanceSubmit" ? ["taskID": .string("task_acceptance1")] : nil
            }
        )
        let payload: [String: Any] = ["clientID": acceptanceID, "token": token,
                                      "origin": "http://127.0.0.1:18766", "objective": "Click the fixture toggle",
                                      "startPaused": false]
        let accepted = try response(handler.handle(request("acceptanceSubmit", payload)))
        XCTAssertEqual((accepted["result"] as? [String: Any])?["taskID"] as? String, "task_acceptance1")

        var cancelAtBoundary = payload; cancelAtBoundary["cancelAfterFirstAction"] = true
        let armed = try response(handler.handle(request("acceptanceSubmit", cancelAtBoundary)))
        XCTAssertEqual((armed["result"] as? [String: Any])?["taskID"] as? String, "task_acceptance1")
        var malformedCancellation = payload; malformedCancellation["cancelAfterFirstAction"] = "yes"
        XCTAssertEqual(errorCode(try response(handler.handle(request("acceptanceSubmit", malformedCancellation)))), "invalid_request")

        var wrongOrigin = payload; wrongOrigin["origin"] = "https://example.com"
        XCTAssertEqual(errorCode(try response(handler.handle(request("acceptanceSubmit", wrongOrigin)))), "invalid_request")
        var wrongToken = payload; wrongToken["token"] = String(repeating: "c", count: 64)
        XCTAssertEqual(errorCode(try response(handler.handle(request("acceptanceSubmit", wrongToken)))), "acceptance_auth_failed")
    }
}

final class BrowserCommandBrokerTests: XCTestCase {
    func testConnectedExtensionVersionIsValidatedAndClearedOnUnpair() {
        let broker = BrowserCommandBroker()
        XCTAssertNil(broker.extensionVersion)
        broker.recordExtensionVersion("0.1.5")
        XCTAssertEqual(broker.extensionVersion, "0.1.5")
        broker.recordExtensionVersion("bad")
        XCTAssertNil(broker.extensionVersion, "a missing or malformed poll must clear stale version evidence")
        broker.recordExtensionVersion("0.1.4")
        XCTAssertEqual(broker.extensionVersion, "0.1.4")
        broker.clearExtensionVersion()
        XCTAssertNil(broker.extensionVersion)
    }

    func testPollSequenceProvidesContentFreeReconnectEvidence() {
        let broker = BrowserCommandBroker()
        XCTAssertEqual(broker.pollsReceived, 0)
        _ = broker.poll()
        _ = broker.poll()
        XCTAssertEqual(broker.pollsReceived, 2)
    }

    func testPollCorrelatesStructuredObservationAndRejectsLateReplies() async throws {
        let broker = BrowserCommandBroker()
        let taskID = "task-browser-1"
        let work = Task { try await broker.perform(taskID: taskID, method: "observe", payload: ["query": .string("Save")]) }
        var commandEnvelope = broker.poll()
        for _ in 0..<100 where commandEnvelope["idle"] != nil { try await Task.sleep(for: .milliseconds(1)); commandEnvelope = broker.poll() }
        guard case .object(let values)? = commandEnvelope["command"], case .string(let commandID)? = values["commandId"] else { return XCTFail("Expected command") }
        XCTAssertEqual(values["taskId"], .string(taskID))
        let result: NativeBridgeJSON = .object(["title": .string("Fixture"), "elements": .array([.object(["id": .string("d0")])])])
        XCTAssertTrue(broker.complete(taskID: taskID, commandID: commandID, result: result))
        let actual = try await work.value; XCTAssertEqual(actual, result)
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
    func testActiveCommandCancellationResumesCallerAndQueuesRelay() async throws {
        let broker = BrowserCommandBroker(commandTimeout: .seconds(5))
        let work = Task { try await broker.perform(taskID: "active-cancel", method: "act", payload: [:]) }
        var active: [String: NativeBridgeJSON]?
        for _ in 0..<100 {
            if case .object(let values)? = broker.poll()["command"] { active = values; break }
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(active?["method"], .string("act"))
        broker.cancel(taskID: "active-cancel")
        do { _ = try await work.value; XCTFail("Expected active command cancellation") }
        catch is CancellationError { }
        guard case .object(let relay)? = broker.poll()["command"] else { return XCTFail("Expected active cancel relay") }
        XCTAssertEqual(relay["method"], .string("cancel"))
    }
    func testCancelledTaskTombstonesStayBounded() {
        let broker = BrowserCommandBroker()
        for i in 0..<10_000 { broker.cancel(taskID: "bounded-\(i)") }
        XCTAssertLessThanOrEqual(broker.retainedCancelledTaskCount, 512)
    }
    func testPauseStopsDispatchAtCommandBoundaryAndResumeContinues() async throws {
        let broker = BrowserCommandBroker(), id = "pause-me"
        broker.pause(taskID: id)
        let work = Task { try await broker.perform(taskID: id, method: "observe", payload: [:]) }
        try await Task.sleep(for: .milliseconds(2))
        XCTAssertEqual(broker.poll()["idle"], .bool(true))
        broker.resume(taskID: id)
        let command = try await waitForCommand(broker)
        XCTAssertTrue(broker.complete(taskID: id, commandID: command, result: .object(["title": .string("ok")])))
        _ = try await work.value
    }

    func testCommandTimeoutUnpausesAndRelaysCancellation() async {
        let broker = BrowserCommandBroker(commandTimeout: .milliseconds(10))
        broker.pause(taskID: "timeout-me")
        do {
            _ = try await broker.perform(taskID: "timeout-me", method: "observe", payload: [:])
            XCTFail("Expected command timeout")
        } catch let error as BrowserCommandBroker.BrokerError {
            if case .timeout = error {} else { XCTFail("Unexpected error: \(error)") }
        } catch { XCTFail("Unexpected error: \(error)") }
        guard case .object(let command)? = broker.poll()["command"],
              case .string("cancel")? = command["method"] else { XCTFail("Timed out browser work did not receive cancellation"); return }
    }

    private func waitForCommand(_ broker: BrowserCommandBroker) async throws -> String {
        for _ in 0..<100 {
            if case .object(let command)? = broker.poll()["command"], case .string(let id)? = command["commandId"] { return id }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw BrowserCommandBroker.BrokerError.timeout
    }
}

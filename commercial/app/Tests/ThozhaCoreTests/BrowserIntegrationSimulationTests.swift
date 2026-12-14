import Foundation
import XCTest
@testable import ThozhaCore

final class BrowserIntegrationSimulationTests: XCTestCase {
    func testInterleavedBrowserObservationsRejectReusedElementIDAndCarryFreshIdentity() async throws {
        let broker = BrowserCommandBroker()
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "generation-scope", browserName: "Dia")
        let firstTask = Task { try await environment.observe(app: "Dia") }
        let (firstID, firstCommand, firstMethod, _) = try await next(broker)
        XCTAssertEqual(firstMethod, "observe")
        XCTAssertTrue(broker.complete(taskID: firstID, commandID: firstCommand, result: .object([
            "title": .string("Fixture"), "url": .string("https://example.invalid/"),
            "documentToken": .string("doc"), "observationToken": .string("generation-1"),
            "tabId": .number(17), "text": .string("State: ready"),
            "elements": .array([.object(["id": .string("d0"), "role": .string("button"), "label": .string("Continue")])])
        ])))
        let first = try await firstTask.value
        let staleElement = try XCTUnwrap(first.elements.first { $0.id == "d0" })

        let secondTask = Task { try await environment.observe(app: "Dia") }
        let (secondID, secondCommand, secondMethod, _) = try await next(broker)
        XCTAssertEqual(secondMethod, "observe")
        XCTAssertTrue(broker.complete(taskID: secondID, commandID: secondCommand, result: .object([
            "title": .string("Fixture"), "url": .string("https://example.invalid/"),
            "documentToken": .string("doc"), "observationToken": .string("generation-2"),
            "tabId": .number(17), "text": .string("State: ready"),
            "elements": .array([.object(["id": .string("d0"), "role": .string("button"), "label": .string("Continue")])])
        ])))
        let second = try await secondTask.value
        XCTAssertEqual(first.elements.first?.id, second.elements.first?.id, "the fixture models a reused DOM id")
        XCTAssertNotEqual(first.browserObservationToken, second.browserObservationToken)
        do {
            _ = try await environment.perform(PlanStep(action: "click", target: "Continue"), on: staleElement, in: first)
            XCTFail("an element from the earlier observation generation must be rejected")
        } catch BrowserEnvironmentError.staleTarget {
            // expected: no command can act through an interleaved observation
        }
        XCTAssertNil(broker.poll()["command"])

        let freshElement = try XCTUnwrap(second.elements.first { $0.id == "d0" })
        let acting = Task { try await environment.perform(PlanStep(action: "click", target: "Continue"), on: freshElement, in: second) }
        let (actionTask, actionCommand, actionMethod, actionPayload) = try await next(broker)
        XCTAssertEqual(actionMethod, "act")
        XCTAssertEqual(actionPayload["observationToken"], .string("generation-2"))
        guard case .object(let action)? = actionPayload["action"] else { return XCTFail("missing action") }
        XCTAssertEqual(action["targetRole"], .string("button"))
        XCTAssertEqual(action["targetLabel"], .string("Continue"))
        XCTAssertTrue(broker.complete(taskID: actionTask, commandID: actionCommand, result: .object(["dispatched": .bool(true)])))
        let acted = try await acting.value
        XCTAssertTrue(acted)
    }

    func testChangedElementRoleOrLabelIsRefusedBeforeBrowserDispatch() async throws {
        let broker = BrowserCommandBroker()
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "changed-target", browserName: "Dia")
        let observing = Task { try await environment.observe(app: "Dia") }
        let (task, command, _, _) = try await next(broker)
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object([
            "title": .string("Fixture"), "url": .string("https://example.invalid/"),
            "documentToken": .string("doc"), "observationToken": .string("generation"),
            "tabId": .number(17), "text": .string("State: ready"),
            "elements": .array([.object(["id": .string("d0"), "role": .string("button"), "label": .string("Continue")])])
        ])))
        let observation = try await observing.value
        let original = try XCTUnwrap(observation.elements.first)
        let changed = UIElement(id: original.id, role: "link", label: "Continue elsewhere")
        do {
            _ = try await environment.perform(PlanStep(action: "click", target: "Continue"), on: changed, in: observation)
            XCTFail("changed target role and label must be refused")
        } catch BrowserEnvironmentError.staleTarget {
            // expected
        }
        XCTAssertNil(broker.poll()["command"])
    }

    func testSensitiveBrowserObservationIsRefusedBeforePlannerContext() async throws {
        let broker = BrowserCommandBroker()
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "sensitive-page", browserName: "Dia")
        let observing = Task { try await environment.observe(app: "Dia") }
        let (task, command, _, _) = try await next(broker)
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object([
            "title": .string("Zoho Cliq Chats"), "url": .string("https://cliq.zoho.com/client/"),
            "documentToken": .string("doc"), "observationToken": .string("generation"),
            "tabId": .number(17), "text": .string("private conversation data"), "elements": .array([])
        ])))
        do {
            _ = try await observing.value
            XCTFail("sensitive page content must not escape into planner context")
        } catch BrowserEnvironmentError.sensitivePage {
            // expected: the ObjectiveEngine never receives the text
        }
    }

    func testTabMetadataScopeKeepsOnlyActiveAndObjectiveRelevantTabs() {
        let objective = "Switch to the Gmail tab"
        XCTAssertTrue(BrowserExtensionEnvironment.needsTabMetadata(objective))
        XCTAssertFalse(BrowserExtensionEnvironment.shouldExposeTabMetadata(
            title: "Current page", url: "https://current.example/", active: true, objective: objective))
        XCTAssertTrue(BrowserExtensionEnvironment.shouldExposeTabMetadata(
            title: "Gmail - Inbox", url: "https://mail.google.com/", active: false, objective: objective))
        XCTAssertFalse(BrowserExtensionEnvironment.shouldExposeTabMetadata(
            title: "Company support case", url: "https://support.example/case/123", active: false, objective: objective))
        XCTAssertTrue(BrowserExtensionEnvironment.shouldExposeTabMetadata(
            title: "Company support case", url: "https://support.example/case/123", active: false, objective: "List all tabs"))
        XCTAssertTrue(BrowserExtensionEnvironment.shouldExposeTabMetadata(
            title: "Current page", url: "https://current.example/", active: true, objective: "What is open in the current tab?"))
    }

    func testUnrelatedTabMetadataIsRemovedBeforeNativeObservationEscapes() async throws {
        let broker = BrowserCommandBroker()
        let objective = "Switch to the Invoices tab"
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "tab-scope", objective: objective, browserName: "Dia")
        let observing = Task { try await environment.observe(app: "Dia") }
        let (task, command, method, payload) = try await next(broker)
        XCTAssertEqual(method, "listTabs")
        XCTAssertEqual(payload["query"], .string(objective))
        let rawTabs: [NativeBridgeJSON] = [
            .object(["tabId": .number(1), "title": .string("Current page"), "url": .string("https://current.example/"), "active": .bool(true)]),
            .object(["tabId": .number(2), "title": .string("Invoices"), "url": .string("https://billing.example/invoices"), "active": .bool(false)]),
            .object(["tabId": .number(3), "title": .string("Company support case"), "url": .string("https://support.example/case/123"), "active": .bool(false)]),
            .object(["tabId": .number(4), "title": .string("Gmail Inbox"), "url": .string("https://mail.google.com/"), "active": .bool(false)])
        ]
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object(["tabs": .array(rawTabs)])))
        let observation = try await observing.value
        let tabLabels = observation.elements.filter { $0.role == "browser-tab" }.map(\.label).joined(separator: "\n")
        XCTAssertFalse(tabLabels.contains("Current page"))
        XCTAssertTrue(tabLabels.contains("Invoices"))
        XCTAssertFalse(tabLabels.contains("Company support case"))
        XCTAssertFalse(tabLabels.contains("support.example"))
        XCTAssertFalse(tabLabels.contains("Gmail Inbox"))
        XCTAssertFalse(tabLabels.contains("mail.google.com"))
    }

    func testFixtureMultiTabObservationAndSwitchStayInsideAuthorizedOrigin() async throws {
        let broker = BrowserCommandBroker()
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "fixture-tabs", objective: "Switch to the next tab",
                                                      browserName: "Dia", allowedOrigin: "http://127.0.0.1:18766")
        let observing = Task { try await environment.observe(app: "Dia") }
        let (task, command, method, payload) = try await next(broker)
        XCTAssertEqual(method, "listTabs")
        XCTAssertEqual(payload["query"], .string("Switch to the next tab"))
        let tabs: [NativeBridgeJSON] = [
            .object(["tabId": .number(11), "title": .string("Current fixture"), "url": .string("http://127.0.0.1:18766/"), "active": .bool(true)]),
            .object(["tabId": .number(12), "title": .string("Next fixture"), "url": .string("http://127.0.0.1:18766/next"), "active": .bool(false)]),
            .object(["tabId": .number(13), "title": .string("Private unrelated tab"), "url": .string("https://private.example/account"), "active": .bool(false)])
        ]
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object(["tabs": .array(tabs)])))
        let observation = try await observing.value
        let rows = observation.elements.filter { $0.role == "browser-tab" }
        XCTAssertEqual(rows.count, 1)
        XCTAssertFalse(rows.contains { $0.label.contains("private.example") })

        let forged = UIElement(id: "tab-13", role: "browser-tab", label: "Private unrelated tab · https://private.example/account")
        do {
            _ = try await environment.perform(PlanStep(action: "activate_tab", target: forged.label), on: forged, in: observation)
            XCTFail("unobserved tab target must be rejected")
        } catch BrowserEnvironmentError.staleTarget {
            // expected: a tab outside the current metadata observation is stale
        }
        let nextFixture = try XCTUnwrap(rows.first { $0.id == "tab-12" })
        let switching = Task { try await environment.perform(PlanStep(action: "activate_tab", target: nextFixture.label), on: nextFixture, in: observation) }
        let (switchTask, switchCommand, switchMethod, switchPayload) = try await next(broker)
        XCTAssertEqual(switchMethod, "activateTab")
        XCTAssertEqual(switchPayload["tabId"], .number(12))
        XCTAssertTrue(broker.complete(taskID: switchTask, commandID: switchCommand, result: .object(["confirmed": .bool(true)])))
        let switched = try await switching.value
        XCTAssertTrue(switched)
    }

    func testDiaUsesSharedBrowserPlanningActions() {
        XCTAssertTrue(ModelPlanner.supportsBrowserOperations(for: "Dia"))
        XCTAssertTrue(ModelPlanner.supportsBrowserOperations(for: "Google Chrome"))
        XCTAssertFalse(ModelPlanner.supportsBrowserOperations(for: "Calculator"))
    }

    func testOpeningNewTabDoesNotRequestMetadataPermission() {
        XCTAssertFalse(BrowserExtensionEnvironment.needsTabMetadata("Open https://example.com in a new tab"))
        XCTAssertFalse(BrowserExtensionEnvironment.needsTabMetadata("Open a new tab"))
        XCTAssertTrue(BrowserExtensionEnvironment.needsTabMetadata("Open the Gmail tab"))
        XCTAssertTrue(BrowserExtensionEnvironment.needsTabMetadata("Switch to the other tab"))
        XCTAssertTrue(BrowserExtensionEnvironment.needsTabMetadata("List tabs and select the Docs tab"))
    }

    private func next(_ broker: BrowserCommandBroker) async throws -> (String, String, String, [String: NativeBridgeJSON]) {
        for _ in 0..<100 {
            if case .object(let c)? = broker.poll()["command"],
               case .string(let task)? = c["taskId"], case .string(let id)? = c["commandId"],
               case .string(let method)? = c["method"], case .object(let payload)? = c["payload"] {
                return (task, id, method, payload)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw BrowserCommandBroker.BrokerError.timeout
    }

    func testObjectiveEngineObservesActsAndIndependentlyVerifiesBrowserChange() async throws {
        struct Planner: ObjectivePlanner {
            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                Plan(steps: [PlanStep(action: "press", target: "Continue", expect: "value:Done")], completion: "value:Done")
            }
        }
        let broker = BrowserCommandBroker(), taskID = "browser-sim-1"
        let env = BrowserExtensionEnvironment(broker: broker, taskID: taskID)
        let engine = ObjectiveEngine(env: env, planner: Planner())
        let worker = Task {
            var changed = false
            while !Task.isCancelled {
                let task: String, command: String, method: String
                do { (task, command, method, _) = try await next(broker) }
                catch { if Task.isCancelled { return }; continue }
                if method == "observe" {
                    let page = NativeBridgeJSON.object([
                        "title": .string("Fixture"), "url": .string("https://example.invalid/"),
                        "documentToken": .string("doc-1"), "observationToken": .string("obs-step-\(changed)"), "tabId": .number(42),
                        "text": .string(changed ? "Done" : "Ready"),
                        "elements": .array([.object(["id": .string("d0"), "role": .string("button"),
                                                       "label": .string("Continue"), "disabled": .bool(false)])])
                    ])
                    _ = broker.complete(taskID: task, commandID: command, result: page)
                } else if method == "act" {
                    changed = true
                    _ = broker.complete(taskID: task, commandID: command,
                                        result: .object(["dispatched": .bool(true), "stateChanged": .bool(true)]))
                } else { XCTFail("Unexpected method \(method)") }
            }
        }
        let result = await engine.run(objective: "Continue", app: "Chrome", context: "")
        worker.cancel()
        XCTAssertEqual(result.status, .verified)
    }

    func testNavigationUsesScopedActiveTabAndIsIndependentlyCheckedByAdapter() async throws {
        let broker = BrowserCommandBroker(), env = BrowserExtensionEnvironment(broker: broker, taskID: "browser-nav-1")
        let observing = Task { try await env.observe(app: nil) }
        let (task, command, method, _) = try await next(broker)
        XCTAssertEqual(method, "observe")
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object([
            "title": .string("Fixture"), "url": .string("https://example.invalid/"), "documentToken": .string("doc"),
            "observationToken": .string("obs-navigation"),
            "tabId": .number(9), "text": .string("Page"), "elements": .array([])
        ])))
        let observation = try await observing.value
        let navigation = Task { try await env.perform(PlanStep(action: "navigate", target: "https://example.invalid/new"), on: nil, in: observation) }
        let (navTask, navCommand, navMethod, payload) = try await next(broker)
        XCTAssertEqual(navMethod, "navigate"); XCTAssertEqual(payload["tabId"], .number(9))
        XCTAssertTrue(broker.complete(taskID: navTask, commandID: navCommand, result: .object(["confirmed": .bool(true)])))
        let accepted = try await navigation.value
        XCTAssertTrue(accepted)
    }

    func testOpenTabCreatesAndScopesNewActiveTab() async throws {
        let broker = BrowserCommandBroker(), env = BrowserExtensionEnvironment(broker: broker, taskID: "browser-open-tab-1")
        let observing = Task { try await env.observe(app: nil) }
        let (task, command, _, _) = try await next(broker)
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object([
            "title": .string("Fixture"), "url": .string("https://example.invalid/"), "documentToken": .string("doc"),
            "observationToken": .string("obs-new-tab"),
            "tabId": .number(9), "text": .string("Page"), "elements": .array([])
        ])))
        let observation = try await observing.value
        let opening = Task { try await env.perform(PlanStep(action: "open_tab", target: "https://example.invalid/new"), on: nil, in: observation) }
        let (openTask, openCommand, method, payload) = try await next(broker)
        XCTAssertEqual(method, "openTab")
        XCTAssertEqual(payload["url"], .string("https://example.invalid/new"))
        XCTAssertTrue(broker.complete(taskID: openTask, commandID: openCommand,
                                      result: .object(["confirmed": .bool(true), "tabId": .number(10)])))
        let opened = try await opening.value
        XCTAssertTrue(opened)

        let nextObservation = Task { try await env.observe(app: nil) }
        let (observeTask, observeCommand, observeMethod, observedPayload) = try await next(broker)
        XCTAssertEqual(observeMethod, "observe")
        XCTAssertEqual(observedPayload["tabId"], .number(10))
        XCTAssertTrue(broker.complete(taskID: observeTask, commandID: observeCommand, result: .object([
            "title": .string("New tab"), "url": .string("https://example.invalid/new"), "documentToken": .string("doc-2"),
            "observationToken": .string("obs-new-tab-2"),
            "tabId": .number(10), "text": .string("New page"), "elements": .array([])
        ])))
        let newObservation = try await nextObservation.value
        XCTAssertEqual(newObservation.window, "New tab")
    }

    func testDirectNewTabOperationSkipsObservationOfThePreviouslyActivePage() async throws {
        let broker = BrowserCommandBroker(), env = BrowserExtensionEnvironment(broker: broker, taskID: "browser-open-direct-1")
        let opening = Task { try await env.openNewTab(URL(string: "http://127.0.0.1:18766/")!) }
        let (task, command, method, payload) = try await next(broker)
        XCTAssertEqual(method, "openTab")
        XCTAssertEqual(payload["url"], .string("http://127.0.0.1:18766/"))
        XCTAssertTrue(broker.complete(taskID: task, commandID: command, result: .object([
            "confirmed": .bool(true), "tabId": .number(42)
        ])))
        let opened = try await opening.value
        XCTAssertTrue(opened)
    }

    func testAcceptanceBrowserEnvironmentCannotLeaveAuthorizedFixtureOrigin() async throws {
        let broker = BrowserCommandBroker()
        let environment = BrowserExtensionEnvironment(broker: broker, taskID: "fixture-scope",
                                                      objective: "open another site", browserName: "Dia",
                                                      allowedOrigin: "http://127.0.0.1:18766")
        do {
            _ = try await environment.openNewTab(URL(string: "https://example.com/")!)
            XCTFail("acceptance-scoped environment allowed an external origin")
        } catch BrowserEnvironmentError.outsideAcceptanceOrigin {
            // expected: rejected before any browser command is queued
        }
        XCTAssertNil(broker.poll()["command"])
    }
}

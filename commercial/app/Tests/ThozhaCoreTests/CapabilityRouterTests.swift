import XCTest
@testable import ThozhaCore

final class CapabilityRouterTests: XCTestCase {
    func testCapabilityCatalogExposesExecutionContract() {
        let catalog = CapabilityRouter().capabilities
        XCTAssertEqual(Set(catalog.map(\.id)), Set(CapabilityID.allCases))
        for capability in catalog {
            XCTAssertFalse(capability.information.supportedOperations.isEmpty, "\(capability.id)")
            XCTAssertFalse(capability.information.executionRequirements.isEmpty, "\(capability.id)")
        }
        let browser = try! XCTUnwrap(catalog.first { $0.id == .browserExtension })
        XCTAssertTrue(browser.information.supportedOperations.contains("open_tab_http"))
        XCTAssertTrue(browser.information.authorizationRequirements.contains("optional tabs permission for tab metadata"))
        XCTAssertEqual(browser.information.failureBehavior, .stopOnPermissionDenial)
        let coding = try! XCTUnwrap(catalog.first { $0.id == .codingAgent })
        XCTAssertEqual(coding.information.verification, .independentArtifact)
    }

    func testLiveReadinessSeparatesModelPermissionAndLocalFastPath() {
        let complex = CapabilityRequest(route: .computer, objective: "open an unfamiliar control")
        let noModel = CapabilityReadiness(reasoningAvailable: false, accessibilityGranted: true, codingAvailable: false)
        XCTAssertEqual(CapabilityRouter(noModel.descriptors(for: complex)).select(complex),
                       .unsupported("Gemini reasoning is required for general desktop objectives. Add a Gemini API key in Settings → Conversation."))

        let noAX = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: false, codingAvailable: true)
        XCTAssertEqual(CapabilityRouter(noAX.descriptors(for: complex)).select(complex),
                       .permissionRequired("Accessibility permission is required for this desktop objective."))

        let local = CapabilityRequest(route: .computer, objective: "open Downloads", deterministicLocal: true)
        XCTAssertEqual(CapabilityRouter(noModel.descriptors(for: local)).select(local),
                       .execute(primary: .native, fallback: []))
    }

    func testLiveReadinessPrefersPairedChromeAndUsesAuthorizedNativeFallback() {
        let chrome = CapabilityRequest(route: .browser, objective: "read the active page", app: "Google Chrome")
        let paired = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true, browserPaired: true,
                                         browserConnected: true, codingAvailable: true, browserName: "Google Chrome")
        XCTAssertEqual(CapabilityRouter(paired.descriptors(for: chrome)).select(chrome),
                       .execute(primary: .browserExtension, fallback: []))

        let safari = CapabilityRequest(route: .browser, objective: "read the active page", app: "Safari")
        let readyForSafari = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true,
                                                 browserPaired: true, browserConnected: true, codingAvailable: true,
                                                 browserName: "Safari")
        XCTAssertEqual(CapabilityRouter(readyForSafari.descriptors(for: safari)).select(safari),
                       .execute(primary: .browserNative, fallback: [.browserExtension]))

        let dia = CapabilityRequest(route: .browser, objective: "read the active page", app: "Dia")
        let readyForDia = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true,
                                              browserPaired: true, browserConnected: true, codingAvailable: true,
                                              browserName: "Dia")
        XCTAssertEqual(CapabilityRouter(readyForDia.descriptors(for: dia)).select(dia),
                       .execute(primary: .browserExtension, fallback: []))
    }

    func testExplicitBrowserPageTaskNeverFallsBackWhenExtensionIsDisconnected() {
        let request = CapabilityRequest(route: .browser, objective: "click the fixture button", app: "Dia",
                                        requiresBrowserExtension: true)
        let disconnected = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true,
                                               browserPaired: true, browserConnected: false,
                                               codingAvailable: false, browserName: "Dia")
        XCTAssertEqual(CapabilityRouter(disconnected.descriptors(for: request)).select(request),
                       .unavailable("No authorized capability is currently available."))
    }

    func testCodingCapabilityRequiresAReadyConfiguredBackend() {
        let request = CapabilityRequest(route: .coding, objective: "build a project")
        let unavailable = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true, codingAvailable: false)
        XCTAssertEqual(CapabilityRouter(unavailable.descriptors(for: request)).select(request),
                       .unsupported("Configure and test a coding engine in Settings before starting a coding task."))
    }

    func testOperationSupportFiltersCapabilitiesAndPreservesDeterministicFastPath() {
        let request = CapabilityRequest(route: .browser, objective: "open URL in a new tab", operation: "open_tab",
                                       deterministicLocal: true)
        let ready = CapabilityReadiness(reasoningAvailable: false, accessibilityGranted: false, codingAvailable: false)
        XCTAssertEqual(CapabilityRouter(ready.descriptors(for: request)).select(request),
                       .execute(primary: .native, fallback: []))
        let unsupported = CapabilityRequest(route: .browser, objective: "do arbitrary extension work", operation: "execute_script")
        XCTAssertEqual(CapabilityRouter(ready.descriptors(for: unsupported)).select(unsupported),
                       .unsupported("No capability supports the execute_script operation on this route."))
    }

    func testConversationDoesNotSelectAnExecutor() {
        XCTAssertEqual(CapabilityRouter().select(.init(route: .chat, objective: "hello")), .conversational)
    }

    func testBrowserExtensionIsPreferredAndNativeFallbackIsExplicit() {
        let router = CapabilityRouter([
            .init(id: .browserExtension, routes: [.browser], priority: 0),
            .init(id: .browserNative, routes: [.browser], priority: 10)
        ])
        XCTAssertEqual(router.select(.init(route: .browser, objective: "open tab")),
                       .execute(primary: .browserExtension, fallback: []))
        let disconnected = CapabilityRouter([
            .init(id: .browserExtension, routes: [.browser], priority: 0, availability: .disconnected),
            .init(id: .browserNative, routes: [.browser], priority: 10)
        ])
        XCTAssertEqual(disconnected.select(.init(route: .browser, objective: "open tab")),
                       .execute(primary: .browserNative, fallback: [.browserExtension]))
    }

    func testPermissionDenialNeverFallsBackToAnotherCapability() {
        let router = CapabilityRouter([
            .init(id: .browserExtension, routes: [.browser], priority: 0,
                  availability: .permissionUnavailable("Host access denied")),
            .init(id: .browserNative, routes: [.browser], priority: 10)
        ])
        XCTAssertEqual(router.select(.init(route: .browser, objective: "read page")), .permissionRequired("Host access denied"))
    }

    func testApprovalRequirementDoesNotSelectAnotherExecutor() {
        let router = CapabilityRouter([
            .init(id: .codingAgent, routes: [.coding], priority: 0,
                  availability: .requiresApproval("Choose a workspace")),
            .init(id: .backgroundAgent, routes: [.coding], priority: 10)
        ])
        XCTAssertEqual(router.select(.init(route: .coding, objective: "edit project")), .approvalRequired("Choose a workspace"))
    }

    func testNoProviderReportsUnavailableReasonInsteadOfStartingAnotherExecutor() {
        let router = CapabilityRouter([
            .init(id: .native, routes: [.computer], priority: 0, availability: .disconnected),
            .init(id: .desktop, routes: [.computer], priority: 10,
                  availability: .unsupported("Choose and test a reasoning engine."))
        ])
        XCTAssertEqual(router.select(.init(route: .computer, objective: "open an unfamiliar control")),
                       .unsupported("Choose and test a reasoning engine."))
    }

    func testSensitivityAndStrategyPreference() {
        let router = CapabilityRouter([
            .init(id: .native, routes: [.computer], priority: 0, maximumSensitivity: .personal),
            .init(id: .desktop, routes: [.computer], priority: 10, maximumSensitivity: .sensitive)
        ])
        XCTAssertEqual(router.select(.init(route: .computer, objective: "open Downloads", deterministicLocal: true)),
                       .execute(primary: .native, fallback: []))
        XCTAssertEqual(router.select(.init(route: .computer, objective: "inspect private app", sensitivity: .sensitive)),
                       .execute(primary: .desktop, fallback: []))
    }
}

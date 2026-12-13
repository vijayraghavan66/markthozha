import XCTest
@testable import ThozhaCore

final class CapabilityRouterTests: XCTestCase {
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

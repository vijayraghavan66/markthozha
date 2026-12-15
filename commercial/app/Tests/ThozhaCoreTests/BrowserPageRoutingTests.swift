import XCTest
@testable import ThozhaCore
import ThozhaAX

final class BrowserPageRoutingTests: XCTestCase {
    func testExplicitBrowserPageSearchStaysOnExtensionPlannerPath() {
        let objective = "Search the Amazon website for a stainless steel water bottle and leave the results page open."
        // The deterministic parser would otherwise format this as a direct site-search URL.
        XCTAssertEqual(LocalIntent.parse(objective),
                       .search(query: "the Amazon website for a stainless steel water bottle and leave the results page open",
                               site: nil, browser: nil))
        XCTAssertTrue(DesktopAwareness.explicitlyRequestsBrowserPage("In Dia, " + objective))

        // A page request never becomes a native fast-path action, so the request carries no
        // local operation name that the browser-extension planner does not implement.
        XCTAssertNil(BrowserPageRouting.localAction(for: objective, isExplicitBrowserPageRequest: true))
        let request = CapabilityRequest(route: .browser, objective: objective, app: "Dia",
                                        sensitivity: .personal, deterministicLocal: false,
                                        requiresBrowserExtension: true)
        XCTAssertNil(request.operation)
        let ready = CapabilityReadiness(reasoningAvailable: true, accessibilityGranted: true,
                                        browserPaired: true, browserConnected: true,
                                        codingAvailable: false, browserName: "Dia")
        XCTAssertEqual(CapabilityRouter(ready.descriptors(for: request)).select(request),
                       .execute(primary: .browserExtension, fallback: []))

        // An ordinary search that does not ask for a browser page keeps the native fast path.
        XCTAssertEqual(BrowserPageRouting.localAction(for: "search amazon for water bottle in dia",
                                                      isExplicitBrowserPageRequest: false),
                       .search(query: "water bottle", site: "amazon", browser: "Dia"))
    }
}

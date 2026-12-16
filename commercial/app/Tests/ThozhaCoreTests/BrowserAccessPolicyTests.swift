import XCTest
@testable import ThozhaCore

final class BrowserAccessPolicyTests: XCTestCase {
    func testDefaultDeniesUntilConsent() {
        let p = BrowserAccessPolicy()
        XCTAssertFalse(p.allows(host: "a.example", isPrivate: false, owner: .user))
    }
    func testBrowserWideAllowsNewSitesWithoutPrompts() {
        var p = BrowserAccessPolicy(); p.grantBrowserWide()
        XCTAssertTrue(p.allows(host: "never-seen.example", isPrivate: false, owner: .user))
        XCTAssertTrue(p.allows(host: "x.example", isPrivate: false, owner: .agent))
    }
    func testExclusionsWinAndCoverSubdomains() {
        var p = BrowserAccessPolicy(); p.grantBrowserWide(); p.setExcluded("www.Bank.example", true)
        XCTAssertFalse(p.allows(host: "bank.example", isPrivate: false, owner: .user))
        XCTAssertFalse(p.allows(host: "login.bank.example", isPrivate: false, owner: .user))
        XCTAssertTrue(p.allows(host: "notbank.example", isPrivate: false, owner: .user))
        p.setExcluded("bank.example", false)
        XCTAssertTrue(p.allows(host: "bank.example", isPrivate: false, owner: .user))
    }
    func testPrivateTabsStaySeparateEvenWithBrowserWide() {
        var p = BrowserAccessPolicy(); p.grantBrowserWide()
        XCTAssertFalse(p.allows(host: "a.example", isPrivate: true, owner: .user))
        XCTAssertFalse(p.allows(host: "a.example", isPrivate: true, owner: .agent))
    }
    func testImmediateRevocation() {
        var p = BrowserAccessPolicy(); p.grantBrowserWide(); p.revokeBrowserWide()
        XCTAssertFalse(p.allows(host: "a.example", isPrivate: false, owner: .user))
    }
    func testLegacyPerSiteOptInStillWorksWhenBrowserWideOff() {
        var p = BrowserAccessPolicy(); p.toggleAllowed("www.a.example")
        XCTAssertTrue(p.allows(host: "a.example", isPrivate: false, owner: .user))
        XCTAssertFalse(p.allows(host: "b.example", isPrivate: false, owner: .user))
    }
    func testPersistenceRoundTrip() throws {
        var p = BrowserAccessPolicy(); p.grantBrowserWide(); p.setExcluded("x.example", true); p.onboardingAnswered = true
        let q = try JSONDecoder().decode(BrowserAccessPolicy.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(p, q)
        XCTAssertTrue(q.browserWide)
        XCTAssertFalse(q.allows(host: "x.example", isPrivate: false, owner: .user))
    }
    func testDenialReasonsAreAccurate() {
        var p = BrowserAccessPolicy(); p.grantBrowserWide(); p.setExcluded("x.example", true)
        XCTAssertTrue(p.denialReason(host: "x.example", isPrivate: false).contains("excluded"))
        XCTAssertTrue(p.denialReason(host: "y.example", isPrivate: true).contains("Private"))
    }
    func testPageContentCannotChangePolicy() {
        // The policy is a value type mutated only by native UI methods; observed page messages never reach it.
        let s = BrowserContextStore()
        s.register(tab: "t", window: "w", isPrivate: false)
        s.setAuthorized(tab: "t", false)
        _ = s.ingest(tab: "t", message: ["t": "grant_access", "browserWide": true])
        s.setActive(tab: "t")
        s.navigated(tab: "t", url: "https://a.example/", title: "A", kind: "load", authorized: false)
        XCTAssertFalse(s.ingest(tab: "t", message: ["t": "grant_access", "browserWide": true]))
        XCTAssertEqual(s.currentContext()["status"] as? String, "not_permitted")
    }
}

import XCTest
@testable import ThozhaAX
import ThozhaCore

/// P0 privacy: provider-bound observation contains only request-relevant, non-sensitive context.
/// Fixtures are synthetic; no real tabs are read.
final class ObservationPrivacyTests: XCTestCase {
    func fixture() -> DesktopSnapshot {
        var s = DesktopSnapshot()
        s.activeApp = "Dia"; s.runningApps = ["Dia", "Slack", "Notes"]
        s.windows = [.init(title: "ChatGPT", focused: true), .init(title: "Quarterly roadmap", focused: false)]
        s.selectedText = "sk-abcdefghijklmnopqrstuvwxyz123456"
        s.browsers = [.init(app: "Dia", tabs: [
            .init(index: 1, title: "ChatGPT", url: "https://chatgpt.com/", active: false),
            .init(index: 2, title: "Acme internal wiki", url: "https://wiki.acme.corp/page", active: true),
            .init(index: 3, title: "PR #42 secret project", url: "https://github.com/orgs/acme/x", active: false),
            .init(index: 4, title: "Wikipedia", url: "https://en.wikipedia.org/", active: false),
        ], error: nil)]
        return s
    }

    func testRelevantTabOnly() {
        let s = fixture().scoped(to: "is ChatGPT open in Dia?")
        let tabs = s.browsers.flatMap(\.tabs).map(\.title)
        XCTAssertEqual(tabs, ["ChatGPT"])
        XCTAssertEqual(s.browsers.first?.omittedCount, 3)
        XCTAssertFalse(s.promptSummary.contains("acme"))
        XCTAssertFalse(s.promptSummary.contains("Wikipedia"))
        XCTAssertTrue(s.promptSummary.contains("relevant only"))
    }

    func testSensitiveActiveTabNeverSentEvenWhenAskedForActive() {
        let s = fixture().scoped(to: "what is the active tab in Dia")
        XCTAssertFalse(s.promptSummary.contains("wiki.acme.corp"))
    }

    func testBroadStillExcludesSensitive() {
        let s = fixture().scoped(to: "list all my tabs", broad: true)
        let urls = s.browsers.flatMap(\.tabs).map(\.url)
        XCTAssertTrue(urls.contains("https://en.wikipedia.org/"))
        XCTAssertFalse(urls.contains { $0.contains("acme") })
    }

    func testSecretSelectionAndSensitiveAppsDropped() {
        let s = fixture().scoped(to: "explain this selected text")
        XCTAssertNil(s.selectedText)
        XCTAssertFalse(s.runningApps.contains("Slack"))
    }

    func testUnrelatedRequestSendsNoBrowsersOrBackgroundWindows() {
        let s = fixture().scoped(to: "what's 2 plus 2")
        XCTAssertTrue(s.browsers.isEmpty)
        XCTAssertEqual(s.windows.map(\.title), ["ChatGPT"])
    }

    func testExplicitDiaRequestSelectsOnlyDiaAndDoesNotBroadenTabs() {
        XCTAssertEqual(DesktopAwareness.namedBrowser(in: "On the active Dia tab, click Toggle fixture"), "Dia")
        XCTAssertEqual(DesktopAwareness.namedBrowser(in: "Open the page in Arc"), "Arc")
        XCTAssertNil(DesktopAwareness.namedBrowser(in: "Research an arc lamp"))
        XCTAssertTrue(DesktopAwareness.explicitlyRequestsBrowserPage("On the active Dia tab, click Toggle fixture"))
        XCTAssertFalse(DesktopAwareness.explicitlyRequestsBrowserPage("Open Dia settings"))
        XCTAssertTrue(BrowserController.diaCurrentTab.contains("active tab of front window"))
        XCTAssertFalse(BrowserController.diaCurrentTab.contains("title of tabs"))
        XCTAssertFalse(BrowserController.diaCurrentTab.contains("URL of tabs"))
    }

    func testNativeFilePanelMetadataIsExcludedFromProviderObservations() {
        XCTAssertTrue(NativeAXObservationPrivacy.isFilePanel(role: "AXWindow", subrole: "AXStandardWindow",
                                                              title: "Open", hasFileList: true))
        XCTAssertTrue(NativeAXObservationPrivacy.isFilePanel(role: "AXSheet", subrole: nil,
                                                              title: "Save As", hasFileList: true))
        XCTAssertTrue(NativeAXObservationPrivacy.isFilePanel(role: "AXSheet", subrole: nil,
                                                              title: "Save", hasFileList: false),
                      "Collapsed save sheets still contain a private filename field")
        XCTAssertFalse(NativeAXObservationPrivacy.isFilePanel(role: "AXWindow", subrole: "AXStandardWindow",
                                                               title: "Document", hasFileList: true))
        XCTAssertTrue(NativeAXObservationPrivacy.isFilePanel(role: "AXWindow", subrole: "AXDialog",
                                                              title: "Open", hasFileList: false))
        for role in ["AXOutline", "AXTable", "AXBrowser", "AXRow", "AXCell", "AXListItem", "AXStaticText"] {
            XCTAssertTrue(NativeAXObservationPrivacy.suppressesFileListNode(role: role, inFilePanel: true), role)
            XCTAssertFalse(NativeAXObservationPrivacy.suppressesFileListNode(role: role, inFilePanel: false), role)
        }
        XCTAssertFalse(NativeAXObservationPrivacy.suppressesFileListNode(role: "AXButton", inFilePanel: true))
    }

    func testFilePanelEditableFieldsReceiveGenericTargetsWithoutValues() {
        XCTAssertEqual(NativeAXObservationPrivacy.safeFilePanelFieldLabel(
            identifier: "saveAsNameTextField", existingLabel: nil), "file name field")
        XCTAssertEqual(NativeAXObservationPrivacy.safeFilePanelFieldLabel(
            identifier: "directoryPathField", existingLabel: nil), "destination folder field")
        XCTAssertEqual(NativeAXObservationPrivacy.safeFilePanelFieldLabel(
            identifier: "customField", existingLabel: "Private document title"), "file panel text field")
    }

    func testNativeFilePanelsNeverUseScreenshotRecovery() {
        let savePanel = Observation(app: "TextEdit", window: "Untitled",
                                    elements: [UIElement(id: "name", role: "textfield", label: "file name field")],
                                    dialog: ModalDialog(title: "File selection dialog", buttons: ["Cancel"], defaultButton: "Cancel", hasTextInput: true))
        XCTAssertFalse(ObjectiveEngine.allowsVisualRecovery(in: savePanel))
        let ordinaryWindow = Observation(app: "TextEdit", window: "Untitled", elements: [])
        XCTAssertTrue(ObjectiveEngine.allowsVisualRecovery(in: ordinaryWindow))
    }

    func testRecentDocumentMenuLabelsAreExcluded() {
        let menus = NativeAXObservationPrivacy.safeMenus([
            "File > Open Recent > Customer Notes.rtf": true,
            "File > Recent Documents > Internal Plan": true,
            "File > Save As…": true,
            "Format > Make Plain Text": true,
        ])
        XCTAssertEqual(Set(menus.keys), ["File > Save As…", "Format > Make Plain Text"])
    }

    func testSensitiveSitePolicyUsesHostAndTitleBoundaries() {
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://secure.bank.example/", title: "Account"))
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://mail.google.com/", title: "Inbox"))
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://github.com/orgs/acme", title: "Code"))
        XCTAssertFalse(BrowserPrivacyPolicy.isSensitive(url: "https://notbank.example/", title: "Home"))
        XCTAssertFalse(BrowserPrivacyPolicy.isSensitive(url: "https://example.com/", title: "Banking news"))
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://example.com/", title: "Bank account"))
    }

    func testUserExcludedDomainsMatchOnlyTheirHostOrSubdomains() {
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://example.com/", title: "", excludedDomains: ["example.com"]))
        XCTAssertTrue(BrowserPrivacyPolicy.isSensitive(url: "https://mail.example.com/", title: "", excludedDomains: ["example.com"]))
        XCTAssertFalse(BrowserPrivacyPolicy.isSensitive(url: "https://notexample.com/", title: "", excludedDomains: ["example.com"]))
        XCTAssertFalse(BrowserPrivacyPolicy.isSensitive(url: "https://example.com.attacker.test/", title: "", excludedDomains: ["example.com"]))
    }
}

/// Provider boundary: URL parameters, secrets and focused values never leave the machine.
final class ProviderBoundaryTests: XCTestCase {
    func testURLParamsStripped() {
        XCTAssertEqual(ProviderBoundary.sanitizeURL("https://u:p@chatgpt.com/c/123?token=abc&q=salary#x"), "https://chatgpt.com/c/123")
        let s = ProviderBoundary.scrub("see https://example.org/a?session=zzz and bearer abcdefghijklmnopqrstuv")
        XCTAssertFalse(s.contains("session=")); XCTAssertFalse(s.contains("abcdefghijklmnop"))
    }
    func testNestedToolResultScrubbed() {
        let r = ProviderBoundary.scrubResult(["tabs": [["url": "https://x.com/?k=1", "title": "ghp_ABCDEFGHIJKLMNOPQRSTUVWX"]]])
        let t = ((r["tabs"] as? [Any])?.first as? [String: Any])
        XCTAssertEqual(t?["url"] as? String, "https://x.com/")
        XCTAssertEqual(t?["title"] as? String, "[redacted]")
    }
    func testScopedSnapshotDropsQueryAndFieldValue() {
        var s = DesktopSnapshot()
        s.activeApp = "Dia"
        s.focus = .init(role: "textarea", label: "Message", value: "private draft")
        s.browsers = [.init(app: "Dia", tabs: [.init(index: 1, title: "ChatGPT", url: "https://chatgpt.com/?q=private", active: true)], error: nil)]
        let a = s.scoped(to: "is chatgpt open")
        XCTAssertEqual(a.browsers.first?.tabs.first?.url, "https://chatgpt.com/")
        XCTAssertNil(a.focus?.value)
        XCTAssertEqual(s.scoped(to: "what did I type in the composer").focus?.value, "private draft")
    }
}

import SwiftUI
import WebKit
import AppKit

// Page-level WKWebView observation/navigation/zoom/find/extraction adapted from
// Aether (https://github.com/Worth-Doing/aether, MIT, rev d9ebeb9). See THIRD_PARTY_COMPONENTS.md.

/// One live web view. Owned by `BrowserStore`; the view is never recreated on UI-mode changes.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    enum Owner: String, Codable { case user, agent }
    let id = UUID()
    let owner: Owner
    let isPrivate: Bool
    let webView: WKWebView
    @Published var url: URL?
    @Published var title = "New tab"
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var progress = 0.0
    @Published var zoom: CGFloat = 1
    @Published var suspended = false
    @Published var group: String?
    var lastActive = Date()
    var onNewTab: ((URL) -> Void)?
    var onDownload: ((URL) -> Void)?
    private var obs: [NSKeyValueObservation] = []

    init(owner: Owner, isPrivate: Bool, store: WKWebsiteDataStore) {
        self.owner = owner; self.isPrivate = isPrivate
        let c = WKWebViewConfiguration()
        c.websiteDataStore = (isPrivate || owner == .agent) ? .nonPersistent() : store
        c.preferences.isElementFullscreenEnabled = true
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: c)
        super.init()
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.navigationDelegate = self; webView.uiDelegate = self
        obs = [
            webView.observe(\.estimatedProgress) { [weak self] w, _ in Task { @MainActor in self?.progress = w.estimatedProgress } },
            webView.observe(\.title) { [weak self] w, _ in Task { @MainActor in if let t = w.title, !t.isEmpty { self?.title = t } } },
            webView.observe(\.url) { [weak self] w, _ in Task { @MainActor in self?.url = w.url } },
            webView.observe(\.canGoBack) { [weak self] w, _ in Task { @MainActor in self?.canGoBack = w.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] w, _ in Task { @MainActor in self?.canGoForward = w.canGoForward } },
            webView.observe(\.isLoading) { [weak self] w, _ in Task { @MainActor in self?.isLoading = w.isLoading } },
        ]
    }

    var host: String { url?.host?.lowercased() ?? "" }

    func load(_ input: String, searchEngine: String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if let u = URL(string: s), let sc = u.scheme, ["http", "https", "file"].contains(sc) { webView.load(URLRequest(url: u)); return }
        if !s.contains(" "), s.contains("."), let u = URL(string: "https://\(s)") { webView.load(URLRequest(url: u)); return }
        let q = s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
        let base = searchEngine == "google" ? "https://www.google.com/search?q=" : "https://duckduckgo.com/?q="
        if let u = URL(string: base + q) { webView.load(URLRequest(url: u)) }
    }

    func setZoom(_ z: CGFloat) { let v = min(max(z, 0.3), 3); webView.pageZoom = v; zoom = v }
    func find(_ text: String, forward: Bool = true) {
        guard !text.isEmpty else { webView.evaluateJavaScript("window.getSelection().removeAllRanges()"); return }
        let cfg = WKFindConfiguration(); cfg.backwards = !forward; cfg.wraps = true
        webView.find(text, configuration: cfg) { _ in }
    }

    // MARK: Structured page access (DOM) — page content is untrusted data.
    func pageText(limit: Int = 12000) async -> String {
        let js = "(document.querySelector('article')||document.querySelector('main')||document.body).innerText"
        let r = try? await webView.evaluateJavaScript(js) as? String
        return String((r ?? "").prefix(limit))
    }
    func selectedText() async -> String {
        (try? await webView.evaluateJavaScript("String(window.getSelection())") as? String) ?? ""
    }

    private static let snapshotJS = """
    (function(){var out=[],i=0;document.querySelectorAll('a[href],button,input,select,textarea,[role=button],[role=link],[contenteditable=true]').forEach(function(e){
      var r=e.getBoundingClientRect();if(r.width<2||r.height<2)return;var cs=getComputedStyle(e);if(cs.visibility==='hidden'||cs.display==='none')return;
      e.setAttribute('data-thozha-i',String(i));
      var t=(e.getAttribute('aria-label')||e.innerText||e.value||e.placeholder||e.title||e.name||'').toString().trim().slice(0,80);
      out.push({i:i,tag:e.tagName.toLowerCase(),type:e.type||'',role:e.getAttribute('role')||'',text:t,secret:(e.type==='password')});i++;if(i>=120)return;});return JSON.stringify(out);})()
    """
    struct Element: Codable { let i: Int; let tag: String; let type: String; let role: String; let text: String; let secret: Bool }
    func snapshot() async -> [Element] {
        guard let s = try? await webView.evaluateJavaScript(Self.snapshotJS) as? String, let d = s.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([Element].self, from: d)) ?? []
    }
    /// Returns nil on success or an error string. Password fields are never typed into.
    func click(_ index: Int) async -> String? {
        let js = "(function(){var e=document.querySelector('[data-thozha-i=\"\(index)\"]');if(!e)return 'missing';e.scrollIntoView({block:'center'});e.click();return 'ok'})()"
        return (try? await webView.evaluateJavaScript(js) as? String) == "ok" ? nil : "Element \(index) not found; re-read the page."
    }
    func type(_ index: Int, text: String) async -> String? {
        let esc = (try? String(data: JSONEncoder().encode(text), encoding: .utf8)) ?? "\"\""
        let js = "(function(){var e=document.querySelector('[data-thozha-i=\"\(index)\"]');if(!e)return 'missing';if(e.type==='password')return 'secret';e.focus();if(e.isContentEditable){e.innerText=\(esc)}else{e.value=\(esc)};e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));return 'ok'})()"
        switch try? await webView.evaluateJavaScript(js) as? String {
        case "ok": return nil
        case "secret": return "Refused: password fields are never filled by the assistant."
        default: return "Element \(index) not found; re-read the page."
        }
    }
    func scroll(by dy: Int) { webView.evaluateJavaScript("window.scrollBy(0,\(dy))") }

    func suspend() {
        guard !suspended, !isLoading else { return }
        webView.stopLoading(); suspended = true
        webView.loadHTMLString("", baseURL: nil)
    }

    var onVisit: ((URL, String) -> Void)?
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if !isPrivate, owner == .user, let u = w.url, ["http", "https"].contains(u.scheme ?? "") { onVisit?(u, w.title ?? u.host ?? "") }
    }

    // MARK: WKNavigationDelegate / UI
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let u = a.request.url, ["mailto", "tel"].contains(u.scheme ?? "") { NSWorkspace.shared.open(u); decisionHandler(.cancel); return }
        decisionHandler(a.shouldPerformDownload ? .download : .allow)
    }
    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(r.canShowMIMEType ? .allow : .download)
    }
    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { d.delegate = self }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { d.delegate = self }
    private var dest: [ObjectIdentifier: URL] = [:]
    func download(_ d: WKDownload, decideDestinationUsing r: URLResponse, suggestedFilename: String) async -> URL? {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var u = dir.appendingPathComponent(suggestedFilename.replacingOccurrences(of: "/", with: "_")); var n = 1
        while FileManager.default.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent("\(n)-" + suggestedFilename.replacingOccurrences(of: "/", with: "_")); n += 1
        }
        dest[ObjectIdentifier(d)] = u; return u
    }
    func downloadDidFinish(_ d: WKDownload) { if let u = dest.removeValue(forKey: ObjectIdentifier(d)) { onDownload?(u) } }
    func download(_ d: WKDownload, didFailWithError e: Error, resumeData: Data?) { dest.removeValue(forKey: ObjectIdentifier(d)) }

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = a.request.url { if let h = onNewTab { h(u) } else { w.load(a.request) } }
        return nil
    }
    func webView(_ w: WKWebView, requestMediaCapturePermissionFor o: WKSecurityOrigin, initiatedByFrame f: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.prompt)   // system + WebKit prompt; never auto-granted
    }
}

struct SavedTab: Codable { var url: String; var title: String; var group: String? }
struct HistoryEntry: Codable, Identifiable, Hashable { var id: String { url }; var url: String; var title: String; var date: Date }
struct Bookmark: Codable, Identifiable, Hashable { var id = UUID(); var url: String; var title: String }
struct WorkspaceSpec: Codable, Identifiable { var id = UUID(); var name: String; var tabs: [SavedTab] }

enum BrowserLayout: String, CaseIterable { case focus = "Focus", workspace = "Workspace", intelligence = "Intelligence" }

/// Single source of truth for browser state. Session, bookmarks and workspaces persist in the app profile.
/// Private and agent tabs use non-persistent data stores and are never written to disk.
@MainActor
final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()
    @Published var tabs: [BrowserTab] = []
    @Published var selected: UUID?
    @Published var split: UUID?
    @Published var layout: BrowserLayout = .workspace
    @Published var bookmarks: [Bookmark] = []
    @Published var workspaces: [WorkspaceSpec] = []
    @Published var activeWorkspace = "Main"
    @Published var downloads: [URL] = []
    @Published var history: [HistoryEntry] = []
    @Published var aiHosts: Set<String> = []
    @Published var searchEngine = "duckduckgo"
    private var dir: URL?
    private let dataStore = WKWebsiteDataStore.default()
    private var janitor: Timer?

    var current: BrowserTab? { tabs.first { $0.id == selected } }
    var userTabs: [BrowserTab] { tabs.filter { $0.owner == .user } }

    func configure(root: URL) {
        guard dir == nil else { return }
        dir = root.appendingPathComponent("browser", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir!, withIntermediateDirectories: true)
        bookmarks = read("bookmarks.json") ?? []
        workspaces = read("workspaces.json") ?? []
        history = read("history.json") ?? []
        aiHosts = Set(read("ai-hosts.json") ?? [String]())
        let saved: [SavedTab] = read("session.json") ?? []
        for s in saved { if let u = URL(string: s.url) { let t = add(u, select: false); t.group = s.group; t.title = s.title } }
        if tabs.isEmpty { newTab() } else { selected = tabs.first?.id }
        janitor = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.suspendIdle() } }
    }

    @discardableResult
    func add(_ url: URL?, owner: BrowserTab.Owner = .user, isPrivate: Bool = false, select: Bool = true) -> BrowserTab {
        let t = BrowserTab(owner: owner, isPrivate: isPrivate, store: dataStore)
        t.onNewTab = { [weak self] u in self?.add(u) }
        t.onDownload = { [weak self] u in self?.downloads.insert(u, at: 0) }
        t.onVisit = { [weak self] u, title in self?.recordVisit(u, title) }
        tabs.append(t)
        if select, owner == .user { self.selected = t.id }   // agent tabs never steal focus
        if let url { t.webView.load(URLRequest(url: url)) }
        return t
    }
    func newTab(private p: Bool = false) { add(nil, isPrivate: p) }
    func close(_ id: UUID) {
        guard let i = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[i].webView.stopLoading(); tabs.remove(at: i)
        if selected == id { selected = userTabs.last?.id }
        if split == id { split = nil }
        if userTabs.isEmpty { newTab() }
        save()
    }
    func select(_ id: UUID) { selected = id; if let t = tabs.first(where: { $0.id == id }) { t.lastActive = Date(); if t.suspended { t.suspended = false; if let u = t.url { t.webView.load(URLRequest(url: u)) } } } }
    func move(_ from: IndexSet, _ to: Int) { tabs.move(fromOffsets: from, toOffset: to) }

    func suspendIdle() {
        for t in tabs where t.id != selected && t.id != split && Date().timeIntervalSince(t.lastActive) > 600 { t.suspend() }
    }

    // Bookmarks, workspaces, AI permission
    func toggleBookmark() {
        guard let t = current, let u = t.url?.absoluteString, !t.isPrivate else { return }
        if let i = bookmarks.firstIndex(where: { $0.url == u }) { bookmarks.remove(at: i) } else { bookmarks.append(Bookmark(url: u, title: t.title)) }
        write(bookmarks, "bookmarks.json")
    }
    func isBookmarked(_ t: BrowserTab?) -> Bool { bookmarks.contains { $0.url == t?.url?.absoluteString } }
    func saveWorkspace(_ name: String) {
        let specs = persistable()
        workspaces.removeAll { $0.name == name }; workspaces.append(WorkspaceSpec(name: name, tabs: specs)); activeWorkspace = name
        write(workspaces, "workspaces.json")
    }
    func openWorkspace(_ w: WorkspaceSpec) {
        for s in w.tabs { if let u = URL(string: s.url) { let t = add(u, select: false); t.group = s.group } }
        activeWorkspace = w.name; selected = userTabs.last?.id
    }
    func toggleAI(host: String) {
        guard !host.isEmpty else { return }
        if aiHosts.contains(host) { aiHosts.remove(host) } else { aiHosts.insert(host) }
        write(Array(aiHosts), "ai-hosts.json")
    }
    func aiAllowed(_ t: BrowserTab) -> Bool { t.owner == .agent || (!t.isPrivate && aiHosts.contains(t.host)) }

    func clearBrowsingData() {
        dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        history = []; write(history, "history.json")
    }

    // History (never records private or agent tabs) and address-bar suggestions.
    func recordVisit(_ u: URL, _ title: String) {
        let s = u.absoluteString
        history.removeAll { $0.url == s }
        history.insert(HistoryEntry(url: s, title: title, date: Date()), at: 0)
        if history.count > 2000 { history.removeLast(history.count - 2000) }
        write(history, "history.json")
    }
    func clearHistory() { history = []; write(history, "history.json") }
    func suggestions(for q: String) -> [HistoryEntry] {
        let n = q.lowercased().trimmingCharacters(in: .whitespaces)
        guard n.count >= 2 else { return [] }
        let marks = bookmarks.map { HistoryEntry(url: $0.url, title: $0.title, date: .distantFuture) }
        return Array((marks + history).filter { $0.url.lowercased().contains(n) || $0.title.lowercased().contains(n) }.prefix(6))
    }

    private func persistable() -> [SavedTab] {
        userTabs.filter { !$0.isPrivate }.compactMap { t in t.url.map { SavedTab(url: $0.absoluteString, title: t.title, group: t.group) } }
    }
    func save() { write(persistable(), "session.json") }

    private func read<T: Decodable>(_ f: String) -> T? {
        guard let d = dir, let data = try? Data(contentsOf: d.appendingPathComponent(f)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    private func write<T: Encodable>(_ v: T, _ f: String) {
        guard let d = dir, let data = try? JSONEncoder().encode(v) else { return }
        try? data.write(to: d.appendingPathComponent(f), options: [.atomic, .completeFileProtection])
    }
}

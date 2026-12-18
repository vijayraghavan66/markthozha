import SwiftUI
import WebKit
import AppKit
import ThozhaCore

/// Hosts every live WKWebView in one container so layout/mode changes never recreate or reload a page.
struct WebHost: NSViewRepresentable {
    let tabs: [BrowserTab]
    let primary: UUID?
    let split: UUID?
    @Binding var fraction: CGFloat

    final class Divider: NSView {
        var onDrag: ((CGFloat) -> Void)?
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func mouseDragged(with e: NSEvent) {
            guard let sv = superview, sv.bounds.width > 0 else { return }
            onDrag?(sv.convert(e.locationInWindow, from: nil).x / sv.bounds.width)
        }
        override func draw(_ r: NSRect) { NSColor.labelColor.withAlphaComponent(0.15).setFill(); NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill() }
    }
    final class Container: NSView {
        var primary: UUID?; var split: UUID?; var fraction: CGFloat = 0.5
        let divider = Divider()
        override var isFlipped: Bool { true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = B.bgNS.cgColor } }
        override func layout() {
            super.layout()
            let ids = [primary, split].compactMap { $0 }
            let two = ids.count > 1
            let leftW = two ? (bounds.width * fraction).rounded() : bounds.width
            for v in subviews {
                guard let wv = v as? WKWebView, let tabID = wv.tag_ else { continue }
                if let i = ids.firstIndex(of: tabID) {
                    wv.isHidden = false
                    wv.frame = i == 0 ? NSRect(x: 0, y: 0, width: leftW - (two ? 3 : 0), height: bounds.height)
                                      : NSRect(x: leftW + 3, y: 0, width: bounds.width - leftW - 3, height: bounds.height)
                } else { wv.isHidden = true }
            }
            divider.isHidden = !two
            divider.frame = NSRect(x: leftW - 3, y: 0, width: 6, height: bounds.height)
            if divider.superview === self { addSubview(divider, positioned: .above, relativeTo: nil) }
            refreshCursors()
        }
        let cursors = AgentCursorOverlay()
        func refreshCursors() {
            if cursors.superview !== self { addSubview(cursors, positioned: .above, relativeTo: nil); cursors.needsRefresh = { [weak self] in self?.refreshCursors() } }
            else if subviews.last !== cursors { addSubview(cursors, positioned: .above, relativeTo: nil) }
            cursors.frame = bounds
            var f: [String: (NSRect, Double)] = [:]
            for v in subviews { if let wv = v as? WKWebView, let id = wv.tag_, !wv.isHidden { f[id.uuidString] = (wv.frame, Double(wv.pageZoom)) } }
            cursors.refresh(frames: f)
        }
    }
    func makeNSView(context: Context) -> Container {
        let c = Container(); c.wantsLayer = true; c.effectiveAppearance.performAsCurrentDrawingAppearance { c.layer?.backgroundColor = B.bgNS.cgColor }
        c.addSubview(c.divider)
        BrowserWindows.restoreCursorPreference()
        AgentCursorModel.shared.onChange = { [weak c] in DispatchQueue.main.async { c?.refreshCursors() } }
        c.divider.onDrag = { f in DispatchQueue.main.async { fraction = min(0.8, max(0.2, f)) } }
        return c
    }
    func updateNSView(_ c: Container, context: Context) {
        let live = Set(tabs.map { ObjectIdentifier($0.webView) })
        for v in c.subviews where v !== c.divider && v !== c.cursors && !live.contains(ObjectIdentifier(v)) { v.removeFromSuperview() }
        for t in tabs where t.webView.superview !== c { t.webView.tag_ = t.id; c.addSubview(t.webView) }
        c.primary = primary; c.split = split; c.fraction = fraction
        c.divider.onDrag = { f in DispatchQueue.main.async { fraction = min(0.8, max(0.2, f)) } }
        c.needsLayout = true; c.window?.invalidateCursorRects(for: c.divider)
    }
}

private var tagKey: UInt8 = 0
extension WKWebView {
    var tag_: UUID? {
        get { objc_getAssociatedObject(self, &tagKey) as? UUID }
        set { objc_setAssociatedObject(self, &tagKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

struct TabIcon: View {
    @ObservedObject var tab: BrowserTab
    var body: some View {
        Group {
            if tab.isPrivate { Image(systemName: "eyeglasses") }
            else if tab.owner == .agent { Image(systemName: "sparkles") }
            else if tab.suspended { Image(systemName: "moon.zzz") }
            else if let f = tab.favicon { Image(nsImage: f).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 3)) }
            else { Image(systemName: "globe") }
        }.font(T.subhead).frame(width: 14, height: 14).foregroundStyle(B.muted)
    }
}

struct BrowserView: View {
    @EnvironmentObject var m: AppModel
    @ObservedObject var store: BrowserStore
    @ObservedObject var ai: BrowserAI
    @MainActor init(store: BrowserStore? = nil) { self.store = store ?? BrowserStore.shared; self.ai = BrowserAI.shared }
    @State private var address = ""
    @State private var sideWidth: CGFloat = 220
    @State private var showFind = false
    @State private var find = ""
    @State private var question = ""
    @State private var wsName = ""
    @State private var sugg: [HistoryEntry] = []
    @State private var hoverPreview: UUID?
    @FocusState private var addressFocused: Bool
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            // Sidebar is always in the hierarchy; its width animates to 0 in Focus so webviews never reflow abruptly.
            sidebar.frame(width: store.layout == .focus ? 0 : sideWidth).clipped()
                .opacity(store.layout == .focus ? 0 : 1).allowsHitTesting(store.layout != .focus)
                .accessibilityHidden(store.layout == .focus)
            if store.layout != .focus { resizer }
            VStack(spacing: 0) {
                toolbar
                if showFind { findBar }
                // Fixed-height slot so the load bar never shifts the page; it fades in/out and retargets on progress.
                ZStack(alignment: .top) {
                    Color.clear.frame(height: 2)
                    if let t = store.current, t.isLoading {
                        ProgressView(value: t.progress).progressViewStyle(.linear).tint(B.text).frame(height: 2)
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.current?.isLoading)
                WebHost(tabs: store.tabs, primary: store.selected, split: store.split, fraction: $store.splitFraction)
                    .overlay { if store.current?.url == nil { newTabPage } }
                    .overlay { AIGlow(active: ai.busy || ai.agentTask != nil).padding(2) }
                    .background { if FramePacingMonitor.enabled { FramePacingProbe(surface: "browser").frame(width: 0, height: 0) } }
                    .overlay(alignment: .bottomTrailing) { VStack(alignment: .trailing, spacing: 8) { ProactiveChip(); BrowserVoiceControl() }.padding(14) }
                    .sheet(isPresented: $store.showHistory) { HistoryBrowser(store: store) }
            }
            if store.layout == .intelligence { Rectangle().fill(B.hairline).frame(width: 1); intelligencePanel.frame(width: 320).transition(.move(edge: .trailing).combined(with: .opacity)) }
        }
        .onAppear { DispatchQueue.main.async { store.askOnboardingConsentIfNeeded() } }
        .animation(reduceMotion ? nil : B.smooth, value: store.layout)
        .animation(reduceMotion ? nil : B.snappy, value: store.tabs.map(\.id))
        .animation(reduceMotion ? nil : B.smooth, value: store.split)
        .animation(reduceMotion ? nil : B.smooth, value: sideWidth == 0)
        .background(B.bg)
        .onChange(of: store.selected) { _, _ in address = store.current?.url?.absoluteString ?? "" }
        .onChange(of: store.current?.url) { _, u in if !addressFocused { address = u?.absoluteString ?? "" } }
        .onChange(of: store.tabs.count) { _, _ in store.save() }
        .onChange(of: store.current?.url) { _, _ in store.save() }
    }

    // MARK: Sidebar (vertical tabs)
    var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.activeWorkspace).font(T.caption).foregroundStyle(B.muted)
                Spacer()
                Menu {
                    Button("New private tab") { store.newTab(private: true) }
                    Divider()
                    ForEach(store.workspaces) { w in Button("Open “\(w.name)”") { store.openWorkspace(w) } }
                    Divider()
                    TextField("Workspace name", text: $wsName)
                    Button("Save tabs as workspace") { if !wsName.isEmpty { store.saveWorkspace(wsName); wsName = "" } }
                    Divider()
                    Button("Clear browsing data…") { store.clearBrowsingData() }
                } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).frame(width: 22).foregroundStyle(B.muted)
                Button { store.newTab() } label: { Image(systemName: "plus") }.buttonStyle(.plain).foregroundStyle(B.muted)
                    .keyboardShortcut("t", modifiers: .command).accessibilityLabel("New tab")
            }.padding(.top, 10)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(groupedTabs, id: \.0) { group, tabs in
                        if let g = group {
                            SectionHeader(text: g).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                                .dropDestination(for: String.self) { items, _ in
                                    guard let s = items.first, let id = UUID(uuidString: s) else { return false }
                                    store.setGroup(id, g); return true
                                }
                        }
                        ForEach(tabs) { t in tabRow(t) }
                    }
                    let agents = store.tabs.filter { $0.owner == .agent }
                    if !agents.isEmpty {
                        SectionHeader(text: "Assistant (background)").padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(agents) { t in tabRow(t) }
                    }
                }
                .motion(.interpolatingSpring(stiffness: 260, damping: 28), value: store.tabs.map(\.id))
            }
            .dropDestination(for: String.self) { items, _ in
                guard let s = items.first else { return false }
                return store.acceptForeign(s)
            }
            if !store.downloads.isEmpty {
                SectionHeader(text: "Downloads")
                ForEach(store.downloads.prefix(4)) { d in DownloadRow(item: d) }
            }
        }.padding(.horizontal, 10).padding(.bottom, 10).background(B.chrome)
    }
    var groupedTabs: [(String?, [BrowserTab])] {
        let u = store.userTabs
        let names = Array(Set(u.compactMap { $0.group })).sorted()
        return [(nil, u.filter { $0.group == nil }.sorted { $0.pinned && !$1.pinned })] + names.map { n in (n, u.filter { $0.group == n }) }
    }
    func tabRow(_ t: BrowserTab) -> some View {
        let sel = store.selected == t.id
        return HStack(spacing: 8) {
            TabIcon(tab: t)
            if !t.pinned { Text(t.title).font(T.callout).lineLimit(1) }
            Spacer(minLength: 0)
            if t.isLoading { ProgressView().controlSize(.mini) }
            Button { store.close(t.id) } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).foregroundStyle(B.muted).opacity(sel ? 1 : 0.4)
                .accessibilityLabel("Close tab")
        }
        .padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
        .modifier(HoverFill(selected: sel))
        .overlay(alignment: .leading) {
            if t.owner == .agent { Capsule().fill(T.amber).frame(width: 2, height: 14).offset(x: -4).accessibilityHidden(true) }
        }
        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity.combined(with: .scale(scale: 0.95))))
        .onTapGesture { store.select(t.id) }
        .draggable(t.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            if let s = items.first, !store.tabs.contains(where: { $0.id.uuidString == s }) { return store.acceptForeign(s) }
            guard let s = items.first, let from = store.tabs.firstIndex(where: { $0.id.uuidString == s }), let to = store.tabs.firstIndex(where: { $0.id == t.id }) else { return false }
            store.move(IndexSet(integer: from), to > from ? to + 1 : to); return true
        }
        .contextMenu {
            Button("Open in split view") { store.split = t.id == store.selected ? nil : t.id }
            Menu("Group") {
                Button("Ungroup") { store.setGroup(t.id, nil) }
                ForEach(store.groupNames, id: \.self) { g in Button(g) { store.setGroup(t.id, g) } }
                Button("New group…") { store.setGroup(t.id, "Group \(store.groupNames.count + 1)") }
            }
            Button(t.pinned ? "Unpin tab" : "Pin tab") { store.togglePin(t.id) }
            Button("Move to new window") {
                if !t.isPrivate, let moved = store.release(t.id) { BrowserWindows.open(adopting: moved) }
            }
            Button("Duplicate") { if let u = t.url { store.add(u) } }
            Button("Copy link") { if let u = t.url { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) } }
            Button("Suspend") { t.suspend() }
            Button("Close") { store.close(t.id) }
        }
        .popover(isPresented: Binding(get: { hoverPreview == t.id && t.preview != nil }, set: { if !$0 { hoverPreview = nil } }), arrowEdge: .trailing) {
            if let p = t.preview { Image(nsImage: p).resizable().scaledToFit().frame(width: 260).padding(6) }
        }
        .onHover { h in
            if h, store.selected != t.id { t.capturePreview(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if t.preview != nil { hoverPreview = t.id } } }
            else if !h, hoverPreview == t.id { hoverPreview = nil }
        }
        .accessibilityElement(children: .combine).accessibilityLabel(t.title).accessibilityAddTraits(sel ? .isSelected : [])
    }
    var resizer: some View {
        Rectangle().fill(B.hairline).frame(width: 1).overlay(Color.clear.frame(width: 8).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1).onChanged { sideWidth = min(360, max(150, sideWidth + $0.translation.width)) }))
            .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
    }

    // MARK: Toolbar
    var toolbar: some View {
        let t = store.current
        return HStack(spacing: 6) {
            nav("sidebar.left", "Toggle sidebar") { withAnimation(.interpolatingSpring(stiffness: 260, damping: 28)) { store.layout = store.layout == .focus ? .workspace : .focus } }
            nav("chevron.left", "Back", enabled: t?.canGoBack == true) { t?.webView.goBack() }.keyboardShortcut("[", modifiers: .command)
            nav("chevron.right", "Forward", enabled: t?.canGoForward == true) { t?.webView.goForward() }.keyboardShortcut("]", modifiers: .command)
            nav(t?.isLoading == true ? "xmark" : "arrow.clockwise", t?.isLoading == true ? "Stop" : "Reload") {
                if t?.isLoading == true { t?.webView.stopLoading() } else { t?.webView.reload() } }.keyboardShortcut("r", modifiers: .command)
            HStack(spacing: 6) {
                Image(systemName: t?.url?.scheme == "https" ? "lock.fill" : "magnifyingglass").font(T.footnote).foregroundStyle(B.muted)
                TextField("Search or enter address", text: $address).textFieldStyle(.plain).font(T.body).focused($addressFocused)
                    .onSubmit { t?.load(address, searchEngine: store.searchEngine); addressFocused = false }
                    .onChange(of: address) { _, v in sugg = addressFocused ? store.suggestions(for: v) : [] }
            }.padding(.horizontal, 12).padding(.vertical, 7).background(B.field, in: Capsule())
            .overlay(Capsule().strokeBorder(B.text.opacity(addressFocused ? 0.30 : 0.06), lineWidth: 1))
            .shadow(color: .black.opacity(addressFocused ? 0.18 : 0), radius: 10, y: 3)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: addressFocused)
            .overlay(alignment: .topLeading) {
                if addressFocused, !sugg.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sugg) { s in
                            Button { t?.load(s.url, searchEngine: store.searchEngine); addressFocused = false; sugg = [] } label: {
                                VStack(alignment: .leading) { Text(s.title).font(T.callout).lineLimit(1); Text(s.url).font(T.caption).foregroundStyle(B.muted).lineLimit(1) }
                                    .padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(4).glassSurface(radius: 12, elevation: 0.8).offset(y: 36).zIndex(10)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -4)))
                }
            }.zIndex(10)
            nav(store.isBookmarked(t) ? "star.fill" : "star", "Bookmark") { store.toggleBookmark() }.keyboardShortcut("d", modifiers: .command)
            Menu {
                Button("Find in page") { showFind.toggle() }.keyboardShortcut("f", modifiers: .command)
                Button("Actual size") { t?.setZoom(1) }
                if !store.bookmarks.isEmpty { Divider(); ForEach(store.bookmarks) { b in Button(b.title) { t?.load(b.url, searchEngine: store.searchEngine) } } }
                Divider()
                Button("Library…") { store.showHistory = true }.keyboardShortcut("y", modifiers: .command)
                Button("Reopen closed tab") { store.reopenClosed() }.keyboardShortcut("t", modifiers: [.command, .shift])
                Button("New private tab") { store.newTab(private: true) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("New browser window") { BrowserWindows.open() }.keyboardShortcut("n", modifiers: .command)
                Button("Next tab") { store.cycle(1) }.keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous tab") { store.cycle(-1) }.keyboardShortcut("[", modifiers: [.command, .shift])
                Button("Toggle split view") { store.split = store.split == nil ? store.userTabs.first { $0.id != store.selected }?.id : nil }.keyboardShortcut("\\", modifiers: .command)
                Button("Zoom in") { t?.setZoom((t?.zoom ?? 1) + 0.1) }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom out") { t?.setZoom((t?.zoom ?? 1) - 0.1) }.keyboardShortcut("-", modifiers: .command)
                Button("Focus address bar") { addressFocused = true }.keyboardShortcut("l", modifiers: .command)
                Button("Close tab") { if let id = store.selected { store.close(id) } }.keyboardShortcut("w", modifiers: .command)
                Divider()
                // Supported passkey/password path: WebKit passkeys and iCloud Keychain autofill in an
                // embedded WKWebView require the associated-domains entitlement (Developer ID). The
                // system browser already has them, so sign-in is handed off there, by the user only.
                if let url = t?.webView.url, url.scheme == "https" {
                    Button("Sign in with passkey or saved password (opens default browser)") { NSWorkspace.shared.open(url) }
                }
                Button("Inspect element (Safari Develop menu)") { t?.webView.isInspectable = true }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 24).foregroundStyle(B.muted)
            if let t, !t.isPrivate, t.owner == .user, !t.host.isEmpty {
                let on = store.aiAllowed(t)
                nav(on ? "checkmark.shield.fill" : "shield", on ? "Assistant allowed on \(t.host) — click to exclude this site" : (store.policy.browserWide ? "Assistant excluded on \(t.host) — click to allow" : "Allow assistant on \(t.host)")) { store.toggleAI(host: t.host) }
            }
            ModeSwitcher(mode: $store.layout)
        }.padding(.horizontal, 10).padding(.vertical, 8).background(B.chrome)
    }
    func nav(_ icon: String, _ label: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(T.calloutMedium).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(enabled ? B.text : B.muted.opacity(0.4)).disabled(!enabled).help(label).accessibilityLabel(label)
    }
    var findBar: some View {
        HStack {
            TextField("Find in page", text: $find).textFieldStyle(.roundedBorder).onSubmit { store.current?.find(find) }
            Button("Previous") { store.current?.find(find, forward: false) }
            Button("Next") { store.current?.find(find) }
            Button("Done") { showFind = false; store.current?.find("") }
        }.padding(8).background(B.chrome2)
    }
    var newTabPage: some View {
        VStack(spacing: 18) {
            Text("Where to?").font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(B.text)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(B.muted)
                TextField("Search or enter address", text: $address).textFieldStyle(.plain).font(.system(size: 15))
                    .onSubmit { store.current?.load(address, searchEngine: store.searchEngine) }
            }.padding(.horizontal, 16).padding(.vertical, 11).frame(maxWidth: 460).background(B.field, in: Capsule())
            if !store.bookmarks.isEmpty {
                HStack(spacing: 14) { ForEach(store.bookmarks.prefix(8)) { b in
                    Button { store.current?.load(b.url, searchEngine: store.searchEngine) } label: {
                        VStack(spacing: 6) {
                            Text(String(b.title.first ?? "•").uppercased()).font(.system(size: 17, weight: .medium))
                                .frame(width: 44, height: 44).background(B.chrome2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Text(b.title).font(T.caption).lineLimit(1).frame(width: 64)
                        }.foregroundStyle(B.text)
                    }.buttonStyle(.plain) } }
            }
            if store.current?.isPrivate == true { Text("Private tab — history, cookies and the assistant are off.").font(T.caption).foregroundStyle(B.muted) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(store.current?.isPrivate == true ? Color.purple.opacity(0.10) : Color.clear).background(B.bg)
    }

    // MARK: Intelligence panel
    var intelligencePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let cp = store.interrupted {
                VStack(alignment: .leading, spacing: 6) {
                    Text("A background task was interrupted").font(T.calloutStrong)
                    Text(cp.objective).font(T.caption).foregroundStyle(B.muted).lineLimit(3)
                    Text("Resuming won't repeat purchases, sends or deletions already done.").font(T.caption).foregroundStyle(B.muted)
                    HStack {
                        Button("Resume") { ai.resumeInterrupted(model: m) }.buttonStyle(BrowserButton(prominent: true))
                        Button("Discard") { ai.discardInterrupted() }.buttonStyle(BrowserButton())
                    }
                }
            }
            Text("Ask about this page").font(.system(size: 15, weight: .semibold))
            if let t = store.current, !store.aiAllowed(t) {
                Text(t.isPrivate ? "Private tabs are never shared with the assistant." : store.policy.denialReason(host: t.host, isPrivate: false))
                    .font(T.caption).foregroundStyle(B.muted)
                if !t.isPrivate, t.owner == .user, !t.host.isEmpty {
                    Button("Allow assistant on \(t.host)") { withAnimation(B.snappy) { store.toggleAI(host: t.host) } }
                        .buttonStyle(BrowserButton(prominent: true))
                }
            }
            HStack {
                TextField("Question or task", text: $question, axis: .vertical).textFieldStyle(.plain).lineLimit(1...4)
                    .padding(8).background(B.chrome2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack {
                Button("Ask") { if let t = store.current { ai.ask(question, tab: t, model: m) } }.buttonStyle(BrowserButton(prominent: true)).disabled(question.isEmpty || ai.busy)
                Button("Summarise") { if let t = store.current { ai.ask("Summarise this page in a few bullet points.", tab: t, model: m) } }.buttonStyle(BrowserButton()).disabled(ai.busy)
                Button("Compare tabs") { if let t = store.current { ai.ask(question.isEmpty ? "Compare these pages." : question, tab: t, model: m, allTabs: store.userTabs.filter { !$0.isPrivate }.prefix(4).map { $0 }) } }.buttonStyle(BrowserButton()).disabled(ai.busy)
            }
            Divider().overlay(B.hairline)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Do it for me").font(T.headline)
                    Text("Each task runs in its own private background tab.").font(T.caption).foregroundStyle(B.muted)
                }
                Spacer()
                if ai.activeRuns.count > 1 { Button("Stop all") { ai.cancelAgent() }.buttonStyle(BrowserButton()) }
            }
            // Concurrent agents are started here; each may run while you keep browsing.
            Button { ai.runAgent(question, startURL: nil, model: m) } label: { Label("Start background task", systemImage: "sparkles") }
                .buttonStyle(BrowserButton(prominent: true)).disabled(question.isEmpty)
            if !ai.status.isEmpty && ai.runs.isEmpty { Text(ai.status).font(T.caption).foregroundStyle(B.muted) }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ai.runs.reversed()) { r in BrowserRunCard(run: r, ai: ai) }
                    if ai.runs.isEmpty, !ai.answer.isEmpty { Text(ai.answer).font(T.body).textSelection(.enabled) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16).background(B.chrome)
    }
}

/// One concurrent browser agent with individual pause / resume / stop and its live step log.
struct BrowserRunCard: View {
    @ObservedObject var run: BrowserAI.Run
    let ai: BrowserAI
    @State private var showLog = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if !run.finished && !run.paused { AgentActivityDot() }
                else { Image(systemName: run.finished ? (run.ok ? "checkmark.circle.fill" : "xmark.circle.fill") : "pause.circle.fill")
                        .foregroundStyle(run.finished ? (run.ok ? T.ok : T.danger) : B.muted).font(T.callout) }
                Text(run.objective).font(T.calloutStrong).lineLimit(2)
                Spacer(minLength: 4)
            }
            Text(run.status).font(T.caption).foregroundStyle(B.muted)
            if !run.answer.isEmpty { Text(run.answer).font(T.callout).textSelection(.enabled).lineLimit(showLog ? nil : 4) }
            HStack(spacing: 6) {
                if !run.finished {
                    Button(run.paused ? "Resume" : "Pause") { ai.setPaused(run, !run.paused) }.buttonStyle(BrowserButton())
                        .accessibilityLabel(run.paused ? "Resume browser agent" : "Pause browser agent")
                    Button("Stop") { ai.cancel(run) }.buttonStyle(BrowserButton()).accessibilityLabel("Stop browser agent")
                }
                if let tab = run.tab, !run.finished, BrowserStore.shared.tabs.contains(where: { $0.id == tab.id }) {
                    Button("Watch") { BrowserStore.shared.selected = tab.id }.buttonStyle(BrowserButton())
                }
                Spacer()
                if !run.log.isEmpty {
                    Button(showLog ? "Hide steps" : "Steps (\(run.log.count))") { withAnimation(B.snappy) { showLog.toggle() } }
                        .buttonStyle(.plain).font(T.caption).foregroundStyle(B.muted)
                }
            }
            if showLog {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(run.log.suffix(30).enumerated()), id: \.offset) { _, l in Text(l).font(T.mono).foregroundStyle(B.muted).lineLimit(2) }
                }.transition(.opacity)
            }
        }
        .padding(12)
        .glassSurface(radius: 14, elevation: 0.35)
        .accessibilityElement(children: .contain)
    }
}

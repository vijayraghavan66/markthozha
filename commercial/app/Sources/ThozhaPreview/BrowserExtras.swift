import SwiftUI
import AppKit
import ThozhaCore

/// Lets browser code (which has no SwiftUI environment) reach the single AppModel.
@MainActor
final class AppModelHandle { static let shared = AppModelHandle(); weak var model: AppModel? }

/// Secondary browser windows: each has its own session-only store (never writes the primary profile).
@MainActor
enum BrowserWindows {
    private static var windows: [NSWindow] = []
    /// Restores the saved cursor preference (default on).
    static func restoreCursorPreference() {
        if UserDefaults.standard.object(forKey: "thozha.agentCursor.enabled") != nil { AgentCursorModel.shared.enabled = UserDefaults.standard.bool(forKey: "thozha.agentCursor.enabled") }
    }
    static var windowList: [[String: Any]] { windows.enumerated().map { ["window": $0.offset + 2, "title": $0.element.title, "tabs": stores[ObjectIdentifier($0.element)]?.userTabs.count ?? 0, "key": $0.element.isKeyWindow] } }
    static func focus(window n: Int) -> Bool { guard let i = BrowserControlMath.extraWindowIndex(n, extraCount: windows.count) else { return false }; windows[i].makeKeyAndOrderFront(nil); return true }
    static func closeWindow(_ n: Int) -> Bool { guard let i = BrowserControlMath.extraWindowIndex(n, extraCount: windows.count) else { return false }; windows[i].close(); return true }
    private static var stores: [ObjectIdentifier: BrowserStore] = [:]
    /// Brings the window hosting `s` forward; false when `s` is the main window's store.
    static func raise(_ s: BrowserStore) -> Bool {
        guard let w = windows.first(where: { stores[ObjectIdentifier($0)] === s }) else { return false }
        w.makeKeyAndOrderFront(nil); return true
    }
    static func open(adopting moved: BrowserTab) { open(url: nil, moved: moved) }
    static func open(url: URL? = nil, moved: BrowserTab? = nil) {
        guard let m = AppModelHandle.shared.model else { return }
        let store = BrowserStore(); store.inherit(from: BrowserStore.shared)
        if let moved { store.isPrimary = false; store.adopt(moved) } else { store.startEphemeral() }
        if let url, let t = store.current { t.webView.load(URLRequest(url: url)) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Thozha Browser"; w.backgroundColor = .black; w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: BrowserView(store: store).environmentObject(m))
        w.center(); w.makeKeyAndOrderFront(nil)
        windows.append(w); stores[ObjectIdentifier(w)] = store
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                store.tabs.forEach { $0.webView.stopLoading() }
                windows.removeAll { $0 === w }; stores[ObjectIdentifier(w)] = nil
            }
        }
    }
}

struct DownloadRow: View {
    @ObservedObject var item: DownloadItem
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11))
                Text(item.name).font(.system(size: 11.5)).lineLimit(1)
                Spacer(minLength: 0)
                switch item.state {
                case .running: Button { item.cancel() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plain).help("Cancel download")
                case .failed, .cancelled: if item.canResume { Button { item.retry() } label: { Image(systemName: "arrow.clockwise.circle") }.buttonStyle(.plain).help(item.resumeData != nil ? "Resume" : "Retry") }
                case .done: Button { if let d = item.dest { NSWorkspace.shared.activateFileViewerSelecting([d]) } } label: { Image(systemName: "magnifyingglass.circle") }.buttonStyle(.plain).help("Show in Finder")
                }
            }
            if item.state == .running { ProgressView(value: item.progress).progressViewStyle(.linear).tint(B.text).frame(height: 2) }
            if let e = item.error { Text(e).font(T.caption).foregroundStyle(T.muted).lineLimit(1) }
        }.foregroundStyle(B.text.opacity(0.85))
    }
    var icon: String {
        switch item.state { case .running: "arrow.down.circle"; case .done: "checkmark.circle"; case .failed: "exclamationmark.circle"; case .cancelled: "stop.circle" }
    }
}

struct HistoryBrowser: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var q = ""
    @State private var tab = 0
    @State private var confirmClear = false
    private func match(_ u: String, _ t: String) -> Bool {
        let n = q.lowercased(); return n.isEmpty || u.lowercased().contains(n) || t.lowercased().contains(n)
    }
    private func open(_ u: String) { store.current?.load(u, searchEngine: store.searchEngine); dismiss() }
    private func row(_ title: String, _ sub: String, _ u: String, remove: @escaping () -> Void) -> some View {
        HStack {
            Button { open(u) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.isEmpty ? u : title).font(.system(size: 12.5)).lineLimit(1)
                    Text(sub).font(T.caption).foregroundStyle(B.muted).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button(action: remove) { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(B.muted).help("Remove")
        }.padding(.horizontal, 10).padding(.vertical, 6).modifier(HoverFill(selected: false))
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Picker("", selection: $tab) { Text("Bookmarks").tag(0); Text("History").tag(1); Text("Downloads").tag(2); Text("Settings").tag(3) }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 340)
                if tab < 2 {
                    HStack { Image(systemName: "magnifyingglass").foregroundStyle(B.muted)
                        TextField("Search", text: $q).textFieldStyle(.plain) }
                        .padding(.horizontal, 10).padding(.vertical, 6).background(B.field, in: Capsule())
                }
                Spacer(minLength: 0)
                if tab == 1 { Button("Clear all") { store.clearHistory() }.buttonStyle(BrowserButton()) }
                Button("Done") { dismiss() }.buttonStyle(BrowserButton(prominent: true)).keyboardShortcut(.cancelAction)
            }
            ScrollView {
                LazyVStack(spacing: 1) {
                    switch tab {
                    case 0:
                        ForEach(store.bookmarks.filter { match($0.url, $0.title) }) { b in
                            row(b.title, b.url, b.url) { withAnimation(B.snappy) { store.removeBookmark(b.id) } }
                        }
                        if store.bookmarks.isEmpty { Text("No bookmarks yet — press ⌘D on a page.").font(T.caption).foregroundStyle(B.muted).padding(30) }
                    case 1:
                        ForEach(store.history.filter { match($0.url, $0.title) }.prefix(400)) { h in
                            row(h.title, "\(h.url) · \(h.date.formatted(date: .abbreviated, time: .shortened))", h.url) { withAnimation(B.snappy) { store.removeHistory(h.url) } }
                        }
                    case 3:
                        VStack(alignment: .leading, spacing: 14) {
                            Picker("Search engine", selection: $store.searchEngine) {
                                Text("DuckDuckGo").tag("duckduckgo"); Text("Google").tag("google")
                            }.pickerStyle(.segmented).frame(width: 280)
                            Toggle("Let Thozha's assistant use this browser", isOn: Binding(get: { store.policy.browserWide }, set: { store.setBrowserWide($0) }))
                            Text("Browsing, reading, clicking, typing, tabs, media and downloads need no per-site prompts. Passwords, codes and payment details stay protected; purchases, payments, sending and deletions still ask. Private tabs are never shared.").font(T.caption).foregroundStyle(B.muted)
                            Toggle("Show the AI cursor while Thozha works in the browser", isOn: Binding(get: { AgentCursorModel.shared.enabled }, set: { AgentCursorModel.shared.enabled = $0; UserDefaults.standard.set($0, forKey: "thozha.agentCursor.enabled") }))
                            Text("A separate on-screen pointer that appears only for actions that really ran. It never moves your own mouse.").font(T.caption).foregroundStyle(B.muted)
                            Text(store.policy.browserWide ? "Excluded sites" : "Sites the assistant may read").font(.system(size: 12, weight: .semibold))
                            let hosts = store.policy.browserWide ? store.policy.excludedHosts : store.policy.allowedHosts
                            if hosts.isEmpty { Text("None.").font(T.caption).foregroundStyle(B.muted) }
                            ForEach(hosts.sorted(), id: \.self) { h in
                                HStack { Image(systemName: store.policy.browserWide ? "nosign" : "checkmark.shield.fill"); Text(h).font(.system(size: 12.5)); Spacer()
                                    Button(store.policy.browserWide ? "Remove" : "Revoke") { store.toggleAI(host: h) }.buttonStyle(BrowserButton()) }
                            }
                            Divider()
                            Button("Clear all browsing data…") { confirmClear = true }.buttonStyle(BrowserButton())
                                .confirmationDialog("Clear all browsing data?", isPresented: $confirmClear, titleVisibility: .visible) {
                                    Button("Clear data", role: .destructive) { store.clearBrowsingData() }
                                    Button("Cancel", role: .cancel) {}
                                } message: { Text("This removes cookies, cache, site storage and history. It can't be undone.") }
                            Text("Removes cookies, cache, site storage and history.").font(T.caption).foregroundStyle(B.muted)
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    default:
                        ForEach(store.downloads) { d in DownloadRow(item: d).padding(.horizontal, 10).padding(.vertical, 6) }
                        if store.downloads.isEmpty { Text("No downloads this session.").font(T.caption).foregroundStyle(B.muted).padding(30) }
                    }
                }
            }
        }
        .padding(16).frame(width: 600, height: 480).background(B.bg)
        .foregroundStyle(B.text)
    }
}

/// Floating voice control. Starts the existing Gemini Live session (one session, one microphone owner)
/// and gives it page context through the `browser_page` tool, subject to per-site AI permission.
struct BrowserVoiceControl: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        Button { if m.voiceOn { m.stopVoice() } else { m.startVoice() } } label: {
            HStack(spacing: 6) {
                Image(systemName: m.voiceOn ? "waveform" : "mic.fill").symbolEffect(.pulse, isActive: m.voiceOn && !reduceMotion)
                if m.voiceOn { Text(m.voiceStatus).font(T.caption).lineLimit(1).frame(maxWidth: 140).contentTransition(.opacity) }
                if m.revision >= 0, m.tasks.running.contains(where: { $0.parentID == nil }) { AgentActivityDot() }
            }
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().stroke(B.hairline))
            .scaleEffect(m.voiceOn ? 1.0 : 0.98)
        }
        .buttonStyle(.plain).foregroundStyle(B.text)
        .animation(reduceMotion ? nil : B.snappy, value: m.voiceOn)
        .contentTransition(.opacity)
        .accessibilityValue(m.voiceOn ? m.voiceStatus : "Off")
        .help(m.voiceOn ? "Stop voice" : "Talk to Thozha about this page")
        .accessibilityLabel(m.voiceOn ? "Stop voice conversation" : "Start voice conversation about this page")
    }
}

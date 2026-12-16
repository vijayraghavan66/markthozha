import SwiftUI
import AppKit

/// Lets browser code (which has no SwiftUI environment) reach the single AppModel.
@MainActor
final class AppModelHandle { static let shared = AppModelHandle(); weak var model: AppModel? }

/// Secondary browser windows: each has its own session-only store (never writes the primary profile).
@MainActor
enum BrowserWindows {
    private static var windows: [NSWindow] = []
    static func open(url: URL? = nil) {
        guard let m = AppModelHandle.shared.model else { return }
        let store = BrowserStore(); store.inherit(from: BrowserStore.shared); store.startEphemeral()
        if let url, let t = store.current { t.webView.load(URLRequest(url: url)) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Thozha Browser"; w.backgroundColor = .black; w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: BrowserView(store: store).environmentObject(m))
        w.center(); w.makeKeyAndOrderFront(nil)
        windows.append(w)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                store.tabs.forEach { $0.webView.stopLoading() }
                windows.removeAll { $0 === w }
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
    var results: [HistoryEntry] {
        let n = q.lowercased()
        return n.isEmpty ? store.history : store.history.filter { $0.url.lowercased().contains(n) || $0.title.lowercased().contains(n) }
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                TextField("Search history", text: $q).textFieldStyle(.roundedBorder)
                Button("Clear all") { store.clearHistory() }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            List(results.prefix(400)) { h in
                Button { store.current?.load(h.url, searchEngine: store.searchEngine); dismiss() } label: {
                    VStack(alignment: .leading) {
                        Text(h.title).lineLimit(1)
                        Text("\(h.url) · \(h.date.formatted(date: .abbreviated, time: .shortened))").font(T.caption).foregroundStyle(T.muted).lineLimit(1)
                    }
                }.buttonStyle(.plain)
            }
        }.padding(14).frame(width: 560, height: 460)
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
                if m.voiceOn { Text(m.voiceStatus).font(T.caption).lineLimit(1).frame(maxWidth: 140) }
            }
            .font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().stroke(B.hairline))
        }
        .buttonStyle(.plain).foregroundStyle(B.text)
        .animation(reduceMotion ? nil : B.snappy, value: m.voiceOn)
        .help(m.voiceOn ? "Stop voice" : "Talk to Thozha about this page")
        .accessibilityLabel(m.voiceOn ? "Stop voice conversation" : "Start voice conversation about this page")
    }
}

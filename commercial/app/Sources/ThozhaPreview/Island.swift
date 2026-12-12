import AppKit
import SwiftUI
import ThozhaCore

/// Native Dynamic Island (spec F-ISLAND). Non-activating panel over the notch.
/// Collapsed: pure black at notch size; one agent glyph appears beside it only
/// when TaskStore reports running work. Hover expands to Mini Thozha.
@MainActor
final class IslandController {
    private var panel: NSPanel?
    private let model: AppModel

    init(model: AppModel) { self.model = model }

    static func notchRect(_ screen: NSScreen) -> NSRect {
        let f = screen.frame
        if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let w = r.minX - l.maxX, h = screen.safeAreaInsets.top
            return NSRect(x: f.minX + l.maxX, y: f.maxY - h, width: w, height: h)
        }
        return NSRect(x: f.midX - 100, y: f.maxY - 32, width: 200, height: 32)
    }

    func show() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let n = Self.notchRect(screen)
        let size = NSSize(width: 520, height: 360)
        let frame = NSRect(x: n.midX - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.ignoresMouseEvents = false; p.becomesKeyOnlyIfNeeded = true
        p.contentView = NSHostingView(rootView: IslandView(notch: n.size).environmentObject(model))
        p.orderFrontRegardless()
        panel = p
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.panel?.close(); self?.show() }
        }
    }
}

struct IslandView: View {
    @EnvironmentObject var m: AppModel
    let notch: CGSize
    @State var hover = false
    @State var pulse = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    var working: Bool { _ = m.revision; return m.tasks.agentsWorking }

    var body: some View {
        let collapsedW = notch.width + (working ? 44 : 0)
        VStack {
            ZStack(alignment: .top) {
                let level = Double(max(m.micLevel, m.playLevel))
                let glow = min(1, sqrt(level) * 2.4)            // real RMS → perceptual glow
                UnevenRoundedRectangle(bottomLeadingRadius: hover ? 22 : 10, bottomTrailingRadius: hover ? 22 : 10)
                    .fill(Color.black)
                    .frame(width: hover ? 500 : collapsedW, height: hover ? 340 : notch.height)
                    .shadow(color: T.pearl.opacity(glow * 0.7), radius: 12 * glow * 0.6 + 0.01)
                    .animation(.easeOut(duration: 0.12), value: glow)
                if hover {
                    MiniThozha().frame(width: 480, height: 300).padding(.top, notch.height + 4).transition(.opacity)
                } else if working {
                    HStack { Spacer()
                        Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold)).foregroundStyle(T.pearl)
                            .opacity(pulse ? 1 : 0.45).scaleEffect(pulse ? 1 : 0.85)
                            .padding(.trailing, 14) }
                        .frame(width: collapsedW, height: notch.height)
                        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever()) { pulse = true } } }
                }
            }
            .contentShape(Rectangle().size(width: hover ? 500 : collapsedW, height: hover ? 340 : notch.height))
            .onHover { h in withAnimation(reduceMotion ? nil : T.spring) { hover = h } }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : T.spring, value: working)
    }
}

struct MiniThozha: View {
    @EnvironmentObject var m: AppModel
    @State var tab = 0
    @State var open: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Button("Chat") { tab = 0 }.buttonStyle(.plain).foregroundStyle(tab == 0 ? T.pearl : T.muted)
                Button("Activity") { tab = 1; open = nil }.buttonStyle(.plain).foregroundStyle(tab == 1 ? T.pearl : T.muted)
                Spacer()
                Text(m.current?.title ?? "").font(T.caption).foregroundStyle(T.muted).lineLimit(1)
            }.font(.system(size: 12, weight: .medium))
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if tab == 0 {
                        ForEach((m.current?.messages ?? []).suffix(30)) { msg in
                            Text(msg.text).font(.system(size: 12)).foregroundStyle(msg.role == .user ? T.pearl : T.muted)
                                .frame(maxWidth: .infinity, alignment: msg.role == .user ? .trailing : .leading)
                        }
                    } else if let id = open, let t = m.tasks.get(id) {
                        Button("‹ Back") { open = nil }.buttonStyle(.plain).foregroundStyle(T.amber)
                        Text(t.objective).font(.system(size: 12, weight: .semibold))
                        Text(t.state.rawValue).foregroundStyle(stateColour(t.state.rawValue)).font(T.caption)
                        ForEach(m.tasks.children(of: id)) { c in Text("\(c.role): \(c.state.rawValue)").font(T.caption).foregroundStyle(stateColour(c.state.rawValue)) }
                        if let r = t.result { Text(r).font(.system(size: 11)).foregroundStyle(T.muted) }
                        if !t.state.isTerminal { Button("Cancel") { m.cancel(t.id) }.buttonStyle(PearlButton()) }
                    } else {
                        let ts = m.revision >= 0 ? m.tasks.all.filter { $0.parentID == nil }.sorted { $0.created > $1.created }.prefix(20) : []
                        if ts.isEmpty { Text("No tasks").foregroundStyle(T.muted).font(T.caption) }
                        ForEach(Array(ts)) { t in
                            Button { open = t.id } label: {
                                HStack { Circle().fill(stateColour(t.state.rawValue)).frame(width: 6, height: 6)
                                    Text(t.objective).lineLimit(1).font(.system(size: 12)); Spacer() }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            if tab == 0 {
                TextField("Message", text: $m.draft).textFieldStyle(.plain).font(.system(size: 12)).padding(7)
                    .background(T.graphite2, in: RoundedRectangle(cornerRadius: 8)).onSubmit { m.send() }
            }
        }.padding(.horizontal, 14).padding(.bottom, 10).foregroundStyle(T.pearl)
    }
}

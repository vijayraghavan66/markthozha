import AppKit
import SwiftUI
import ThozhaCore

/// Native Dynamic Island (spec F-ISLAND). Non-activating panel over the notch.
///
/// Collapsed: exact notch geometry, pure black, nothing drawn in silence.
/// Voice: full-contour pearl rim driven by real mic/playback RMS.
/// Thinking / agents: horizontal extension only, one small glyph.
/// Hover or click: vertical expansion into Mini Thozha (chat, conversations,
/// activity → task → agent → events). The transparent panel never swallows
/// clicks: mouse events are accepted only inside the visible island shape.
@MainActor
final class IslandController {
    private var panel: NSPanel?
    private let model: AppModel
    private var screenObserver: NSObjectProtocol?
    private(set) var rebuildCount = 0
    var isVisible: Bool { panel?.isVisible == true }
    let geo = IslandGeometry()

    init(model: AppModel) { self.model = model }

    static func notchRect(_ screen: NSScreen) -> NSRect {
        IslandLayout.notch(screen: screen.frame, leftSafeArea: screen.auxiliaryTopLeftArea,
                           rightSafeArea: screen.auxiliaryTopRightArea, topInset: screen.safeAreaInsets.top)
    }

    private var activationObserver: NSObjectProtocol?
    /// Activation handoff: the island briefly expands to greet the user, then settles.
    private func observeActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NotificationCenter.default.addObserver(forName: .thozhaActivated, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                withAnimation(reduce ? nil : .spring(response: 0.55, dampingFraction: 0.78)) { self.geo.pinned = true }
                try? await Task.sleep(nanoseconds: 2_400_000_000)
                withAnimation(reduce ? nil : .spring(response: 0.6, dampingFraction: 0.85)) { self.geo.pinned = false }
            }
        }
    }

    func show() {
        observeActivation()
        guard panel == nil else { return }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.rebuild() }
            }
        }
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let n = Self.notchRect(screen)
        geo.notch = n.size; geo.notchRect = n
        let frame = IslandLayout.panel(screen: screen.frame, notch: n, size: geo.size, overscan: geo.glowBleed)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Owned by `panel`; AppKit must not also release it on close().
        p.isReleasedWhenClosed = false
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.becomesKeyOnlyIfNeeded = true; p.ignoresMouseEvents = false
        geo.panelFrame = frame
        geo.onGeometryChanged = { [weak p, weak geo] in
            guard let p, let geo, let current = NSScreen.screens.first(where: { $0.frame.intersects(p.frame) }) else { return }
            let next = IslandLayout.panel(screen: current.frame, notch: geo.notchRect, size: geo.size, overscan: geo.glowBleed)
            p.setFrame(next, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            geo.panelFrame = next
        }
        // Let the hosting view follow the panel's changing content proposal.
        // Capturing geo.size here freezes the root at its initial collapsed size;
        // the panel can expand while SwiftUI clips the island to that old frame.
        let hitRegion = IslandHitTestView(frame: NSRect(origin: .zero, size: frame.size))
        hitRegion.geometry = geo
        let hosting = NSHostingView(rootView: IslandView()
            .padding(geo.glowBleed)
            .environmentObject(model).environmentObject(geo))
        hosting.frame = hitRegion.bounds
        hosting.autoresizingMask = [.width, .height]
        hitRegion.addSubview(hosting)
        p.contentView = hitRegion
        p.orderFrontRegardless()
        panel = p
    }

    private func closePanel() {
        geo.onGeometryChanged = nil
        panel?.close()
        panel = nil
    }

    /// Captures only the Island's own content view (including transparent overscan),
    /// never the desktop or windows behind it. Used by the disposable visual smoke.
    func captureContentPNG(to url: URL) -> Bool {
        guard let content = panel?.contentView else { return false }
        let rect = content.bounds
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) else { return false }
        content.displayIfNeeded()
        content.cacheDisplay(in: rect, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        do { try data.write(to: url, options: .atomic); return true }
        catch { return false }
    }

    func stop() {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        closePanel()
    }

    private func rebuild() {
        guard screenObserver != nil else { return }
        rebuildCount += 1
        closePanel()
        show()
    }

}

/// The panel includes transparent overscan for shadows, but only the visible
/// island shape may receive clicks. Returning nil lets clicks fall through to
/// ordinary menu-bar controls and applications below the transparent margin.
@MainActor
private final class IslandHitTestView: NSView {
    weak var geometry: IslandGeometry?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let geometry else { return nil }
        let local = convert(point, from: nil)
        let panelBounds = CGRect(origin: .zero, size: bounds.size)
        let visible = IslandLayout.visibleRect(panel: panelBounds, visibleSize: geometry.size,
                                               padding: geometry.expanded ? 8 : 2,
                                               overscan: geometry.glowBleed)
        guard visible.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

/// Shared geometry/hover state (independent horizontal and vertical extents).
@MainActor
final class IslandGeometry: ObservableObject {
    static let expanded = IslandLayout.expanded
    /// Visible width of each side wing outside the notch when an indicator is shown.
    static let wing: CGFloat = IslandLayout.wing
    /// Maximum configured shadow radius (24 pt), with room for the blurred rim.
    /// This transparent margin prevents AppKit clipping the glow at panel bounds.
    let glowBleed: CGFloat = 32
    /// Current wing width (animates with horizontalExtra; indicators stay centred in it).
    var wingWidth: CGFloat { max(0, horizontalExtra / 2) }
    @Published var notch = CGSize(width: 184, height: 32)
    @Published var hovering = false
    @Published var pinned = false
    @Published var horizontalExtra: CGFloat = 0
    /// A contextual notification card is showing (island morphs into a compact card).
    @Published var noticeShown = false
    static let noticeSize = CGSize(width: 380, height: 92)
    var panelFrame: NSRect = .zero
    var notchRect: NSRect = .zero
    var onGeometryChanged: (@MainActor () -> Void)?
    private var retract: DispatchWorkItem?

    var expanded: Bool { hovering || pinned }
    var size: CGSize {
        if expanded { return Self.expanded }
        if noticeShown { return CGSize(width: max(Self.noticeSize.width, notch.width + horizontalExtra), height: notch.height + Self.noticeSize.height - 32) }
        return CGSize(width: notch.width + horizontalExtra, height: notch.height)
    }

    func setHover(_ h: Bool) {
        retract?.cancel()
        if h { hovering = true; return }
        // Short grace period so the pointer can cross the edge without collapse flicker.
        let w = DispatchWorkItem { [weak self] in self?.hovering = false }
        retract = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    /// Screen-space rect of the currently visible shape (top-centred in the panel).
    func hotRect(in frame: NSRect) -> NSRect {
        IslandLayout.visibleRect(panel: frame, visibleSize: size, padding: expanded ? 8 : 2, overscan: glowBleed)
    }
}

struct IslandView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var geo: IslandGeometry
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var terminalTaskID: String?
    @State private var lastSeenTerminalID: String?
    @State private var terminalState: TaskRecord.State?
    @State private var terminalClearTask: Task<Void, Never>?
    @State private var notices = IslandNoticeQueue()
    @State private var shownNotice: IslandNotice?
    @State private var noticeExpiry: Task<Void, Never>?
    @ObservedObject private var runtime = Beta2Runtime.shared

    var working: Bool { _ = m.revision; return m.tasks.agentsWorking }
    var thinking: Bool { m.busy }
    var body: some View {
        let s = geo.size
        let radius: CGFloat = geo.expanded ? 24 : (geo.noticeShown ? 22 : min(10, geo.notch.height * 0.32))
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                IslandGlow(levels: m.levels, shape: shape, size: s, colour: m.glowColour,
                           intensity: m.glowIntensity, spread: m.glowSpread, softness: m.glowSoftness,
                           activity: activityGlow)
                if !geo.expanded, let n = shownNotice {
                    IslandNoticeCard(notice: n, approvable: runtime.pendingApproval?.task == n.taskID,
                                     approve: { runtime.approvePending(m); notices.resolve(taskID: n.taskID); refreshNotice() },
                                     deny: { runtime.denyPending(m); notices.resolve(taskID: n.taskID); refreshNotice() },
                                     open: { notices.dismiss(n.id); refreshNotice(); NSApp.activate(ignoringOtherApps: true)
                                             NotificationCenter.default.post(name: Notification.Name("ThozhaOpenActivity"), object: nil) },
                                     dismiss: { notices.dismiss(n.id); refreshNotice() })
                        .frame(width: s.width - 24, height: s.height - geo.notch.height - 6)
                        .padding(.top, geo.notch.height)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92, anchor: .top)).combined(with: .offset(y: -6)))
                        .id(n.id)
                }
                if geo.expanded {
                    MiniThozha().frame(width: s.width - 28, height: s.height - geo.notch.height - 14)
                        .padding(.top, geo.notch.height + 4)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                } else if shownNotice == nil {
                    // Indicators live only in the wings outside the physical notch. Each wing is
                    // IslandGeometry.wing wide and the indicator is centred in it, so no part can
                    // sit under the camera housing. (Root cause of the clipping: the extension was
                    // split across BOTH sides — 20 pt per side for thinking alone — while the dots
                    // were drawn 12–29 pt from the left edge, i.e. 9 pt inside the notch.)
                    let wings = IslandLayout.wings(totalWidth: s.width, notchWidth: geo.notch.width, height: s.height)
                    HStack(spacing: 0) {
                        ZStack {
                            // Each state cross-fades and scales in place, so a change mid-transition retargets smoothly.
                            if approvalRequired { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 10)).foregroundStyle(T.amber).transition(indicatorTransition).accessibilityLabel("Approval needed") }
                            else if let terminalState { Image(systemName: terminalSymbol(terminalState)).font(.system(size: 10)).foregroundStyle(terminalColour(terminalState)).transition(indicatorTransition) }
                            else if thinking { ThinkingDots().transition(indicatorTransition) }
                            else if m.voiceOn {
                                if m.voicePhase == .executing || m.voicePhase == .connecting || m.voicePhase == .reconnecting || m.voicePhase == .error {
                                    VoiceOrb(levels: m.levels, phase: m.voicePhase, size: 14).transition(indicatorTransition)
                                } else { VoiceBars(levels: m.levels).transition(indicatorTransition) }
                            }
                        }.frame(width: wings.left.width)
                        .animation(reduceMotion ? nil : T.spring, value: indicatorKey)
                        Spacer(minLength: 0)
                        ZStack { if working { AgentGlyph(count: activeTaskCount).transition(indicatorTransition) } }.frame(width: wings.right.width)
                            .animation(reduceMotion ? nil : T.spring, value: working)
                    }.frame(width: s.width, height: s.height).clipped()
                }
            }
            .onTapGesture { if !geo.expanded { geo.pinned = true } }
            .onHover { geo.setHover($0) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: working) { _, _ in updateExtra() }
        .onChange(of: thinking) { _, _ in updateExtra() }
        .onChange(of: m.voiceOn) { _, _ in updateExtra() }
        .onChange(of: approvalRequired) { _, _ in updateExtra() }
        .onChange(of: geo.expanded) { _, _ in refreshNotice(); geo.onGeometryChanged?() }
        .onChange(of: m.revision) { _, _ in refreshTerminalOutcome() }
        .onChange(of: runtime.pendingApproval?.task) { _, id in
            if let id, let p = runtime.pendingApproval {
                notices.post(IslandNotice(taskID: id, kind: .approval, title: String(p.objective.prefix(60)),
                                          detail: "\(p.action.verb) “\(p.action.targetLabel)” — \(p.why)", posted: Date()))
            } else { for n in notices.pending where n.kind == .approval { notices.resolve(taskID: n.taskID) } }
            refreshNotice()
        }
        .onAppear { initializeTerminalOutcome(); updateExtra() }
        .onDisappear { terminalClearTask?.cancel(); terminalClearTask = nil; noticeExpiry?.cancel(); noticeExpiry = nil }
        .background { if FramePacingMonitor.enabled { FramePacingProbe(surface: "island").frame(width: 0, height: 0) } }

        .animation(reduceMotion ? nil : T.morph, value: geo.expanded)
        .animation(reduceMotion ? nil : T.morph, value: geo.horizontalExtra)
        .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.8), value: shownNotice?.id)
    }

    /// Recomputes the visible card from real state; schedules one wake-up at the next expiry (no polling).
    func refreshNotice() {
        notices.expire(now: Date())
        let ctx = IslandNoticeQueue.Context(userSpeaking: m.voicePhase == .listening && m.levels.mic > 0.03,
                                            islandExpanded: geo.expanded, appFrontmost: NSApp.isActive)
        let next = notices.current(ctx)
        if next?.id != shownNotice?.id { shownNotice = next }
        if geo.noticeShown != (next != nil) { geo.noticeShown = next != nil; geo.onGeometryChanged?() }
        noticeExpiry?.cancel()
        let deadlines = notices.pending.compactMap { n in n.lifetime.map { n.posted.addingTimeInterval($0) } }
        guard let soonest = deadlines.min() else { return }
        // Deferred cards (user speaking) are re-evaluated at least every 1.5 s until they expire.
        let wait = max(0.2, min(soonest.timeIntervalSinceNow, next == nil ? 1.5 : .infinity))
        noticeExpiry = Task { @MainActor in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            refreshNotice()
        }
    }

    var indicatorTransition: AnyTransition { reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.6)) }
    /// Which left-wing indicator is showing; drives the in-place transition.
    var indicatorKey: Int { approvalRequired ? 1 : (terminalState != nil ? 2 : (thinking ? 3 : (m.voiceOn ? 4 + (m.voicePhase == .listening || m.voicePhase == .speaking || m.voicePhase == .interrupted ? 0 : 1) : 0))) }

    func updateExtra() {
        // Symmetric wings (the island is centred on the notch): any indicator opens both.
        geo.horizontalExtra = IslandLayout.indicatorExtension(thinking: thinking, working: working,
                                                              approvalRequired: approvalRequired,
                                                              terminalOutcome: terminalState != nil)
        geo.onGeometryChanged?()
    }

    var approvalRequired: Bool { m.tasks.running.contains { $0.state == .awaitingApproval } }
    var activeTaskCount: Int { m.tasks.running.filter { $0.state == .running || $0.state == .verifying }.count }
    var activityGlow: Double {
        if approvalRequired { return 0.56 }
        if thinking { return 0.48 }
        if working { return 0.38 }
        if let terminalState {
            switch terminalState {
            case .done: return 0.34
            case .cancelled: return 0.24
            case .failed, .unverified, .interrupted: return 0.46
            case .queued, .running, .awaitingApproval, .verifying, .paused: return 0
            }
        }
        return 0
    }

    func initializeTerminalOutcome() {
        lastSeenTerminalID = m.tasks.all.filter(\.state.isTerminal).max { $0.updated < $1.updated }?.id
    }

    func refreshTerminalOutcome() {
        guard let latest = m.tasks.all.filter(\.state.isTerminal).max(by: { $0.updated < $1.updated }),
              latest.id != lastSeenTerminalID else { return }
        lastSeenTerminalID = latest.id
        if let card = IslandNoticeQueue.notice(taskID: latest.id, parent: latest.parentID, objective: latest.objective,
                                               state: latest.state, result: latest.result, now: Date()) {
            notices.post(card); refreshNotice()
        }
        terminalTaskID = latest.id
        terminalState = latest.state
        terminalClearTask?.cancel()
        updateExtra()
        let id = latest.id
        terminalClearTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled, terminalTaskID == id else { return }
            terminalState = nil
            terminalTaskID = nil
            updateExtra()
        }
    }

    func terminalSymbol(_ state: TaskRecord.State) -> String {
        switch state {
        case .done: "checkmark.circle.fill"
        case .cancelled, .interrupted: "xmark.circle.fill"
        case .failed, .unverified: "exclamationmark.triangle.fill"
        case .queued, .running, .awaitingApproval, .verifying, .paused: "circle"
        }
    }

    func terminalColour(_ state: TaskRecord.State) -> Color {
        switch state {
        case .done: T.amber
        case .failed, .unverified: T.danger
        case .cancelled, .interrupted: T.muted
        case .queued, .running, .awaitingApproval, .verifying, .paused: T.pearl
        }
    }
}

/// One minimal animated agent indicator (no counts, no labels).
/// Whole-contour glow driven only by real audio levels; the only view re-rendered per level change.
/// (Replaces a `.task(id: level > 0)` smoothing loop that crashed SwiftUI — EXC_BAD_ACCESS in
/// Task.immediate on build 516efe9 — because its id flipped on every audio frame.)
struct IslandGlow<S: Shape>: View {
    @ObservedObject var levels: AudioLevels
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    let shape: S; let size: CGSize; let colour: Color
    let intensity: Double; let spread: Double; let softness: Double
    let activity: Double
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08, paused: reduceMotion || activity == 0)) { context in
            let phase = reduceMotion ? 1 : (0.5 + 0.5 * sin(context.date.timeIntervalSinceReferenceDate * 2.6))
            let glow = IslandLayout.glowLevel(audioPeak: Double(levels.peak), activity: activity,
                                              pulse: phase, intensity: intensity)
            shape.fill(Color.black).frame(width: size.width, height: size.height)
                // Silence stays clean; thinking/working use their own low-cost pulse.
                .overlay(shape.stroke(colour.opacity(glow), lineWidth: 1.4).blur(radius: CGFloat(softness) * 3))
                .shadow(color: colour.opacity(glow * 0.85), radius: CGFloat(spread) * max(glow, 0.001))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: glow)
        }
    }
}

struct AgentGlyph: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var count: Int = 1
    @State private var spin = false
    // Render-server driven animation: a repeating rotation/opacity is interpolated by Core Animation
    // at the display's native rate (up to 120 Hz) without re-evaluating the SwiftUI body every frame,
    // unlike the previous TimelineView(.animation) which rebuilt this view on every display tick.
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "sparkle").font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(spin ? 360 : 0))
                .opacity(spin ? 1 : 0.75)
            if count > 1 { Text(count > 9 ? "9+" : "\(count)").font(.system(size: 7, weight: .bold)).monospacedDigit()
                .contentTransition(.numericText()) }
        }
        .foregroundStyle(T.pearl)
        .onAppear { guard !reduceMotion else { return }
            withAnimation(.linear(duration: 6).repeatForever(autoreverses: false)) { spin = true } }
        .onChange(of: reduceMotion) { _, r in if r { spin = false } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 1 ? "\(count) agents working" : "Agent working")
    }
}

/// Listening/speaking indicator driven only by the real audio level (no timer of its own).
struct VoiceBars: View {
    @ObservedObject var levels: AudioLevels
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        // Listening shows the real mic; speaking shows real playback (distinct shape + tint).
        let speaking = levels.play > levels.mic
        let p = CGFloat(min(1, sqrt(Double(speaking ? levels.play : levels.mic)) * 2.2))
        let shape: [CGFloat] = speaking ? [0.55, 0.85, 1.0, 0.85, 0.55] : [0.8, 0.6, 1.0, 0.6, 0.8]
        HStack(spacing: 1.8) {
            ForEach(0..<5) { i in
                Capsule().fill(speaking ? T.pearl : T.pearl.opacity(0.78))
                    .frame(width: 2.2, height: reduceMotion ? 6 : 2.5 + 9.5 * p * shape[i])
            }
        }
        .frame(height: 12)
        .animation(reduceMotion ? nil : .interpolatingSpring(stiffness: 420, damping: 26), value: p)
        .accessibilityLabel(speaking ? "Speaking" : "Listening")
    }
}

struct ThinkingDots: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        // Render-server repeat animations (staggered) instead of a per-frame TimelineView body rebuild.
        HStack(spacing: 3) {
            ForEach(0..<3) { i in ThinkingDot(delay: Double(i) * 0.16, reduceMotion: reduceMotion) }
        }.accessibilityLabel("Thinking")
    }
}

private struct ThinkingDot: View {
    let delay: Double; let reduceMotion: Bool
    @State private var on = false
    var body: some View {
        Circle().fill(T.pearl).frame(width: 3.5, height: 3.5)
            .opacity(reduceMotion ? 0.8 : (on ? 1 : 0.3)).scaleEffect(reduceMotion ? 1 : (on ? 1 : 0.75))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true).delay(delay)) { on = true }
            }
    }
}

struct MiniThozha: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var geo: IslandGeometry
    enum Tab { case chat, conversations, activity }
    @State var tab = Tab.chat
    @State var path: [String] = []     // task IDs: parent → child
    @Namespace private var miniNS
    @FocusState var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                tabButton("Chat", .chat); tabButton("Chats", .conversations); tabButton("Activity", .activity)
                Spacer()
                if m.tasks.agentsWorking { AgentGlyph(count: m.tasks.running.filter { $0.state == .running || $0.state == .verifying }.count) }
                Button { geo.pinned.toggle() } label: { Image(systemName: geo.pinned ? "pin.fill" : "pin") }
                    .buttonStyle(.plain).foregroundStyle(geo.pinned ? T.amber : T.muted).help("Keep open")
                Button { m.openWorkspace() } label: { Image(systemName: "macwindow") }
                    .buttonStyle(.plain).foregroundStyle(T.muted).help("Open workspace")
            }.font(.system(size: 12, weight: .medium))
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        switch tab {
                        case .chat: chat
                        case .conversations: conversations
                        case .activity: activity
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.scrollIndicators(.never)
                .onChange(of: m.current?.messages.count) { _, _ in proxy.scrollTo("end") }
                .onChange(of: m.streamingText) { _, _ in proxy.scrollTo("end") }
                .onAppear { proxy.scrollTo("end") }
            }
            let active = m.tasks.all.filter { !$0.state.isTerminal }.sorted { $0.updated > $1.updated }
                .compactMap(VoiceTaskProgress.from)
            if active.count > 1 {
                // Several agents: one compact, individually controllable row per real task.
                VStack(spacing: 4) {
                    ForEach(active.prefix(3), id: \.taskID) { p in
                        TaskControlStrip(progress: p)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                    if active.count > 3 { Text("+\(active.count - 3) more in Activity").font(T.footnote).foregroundStyle(T.muted) }
                }.motion(T.morph, value: active.map(\.taskID))
            } else if let p = active.first {
                TaskControlStrip(progress: p).transition(.opacity)
            }
            if tab == .chat {
                HStack(spacing: 6) {
                    TextField("Message \(m.assistantName)", text: $m.draft).textFieldStyle(.plain).font(.system(size: 12))
                        .focused($typing).padding(8)
                        .background(T.graphite2, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .onSubmit { m.send() }
                        .onChange(of: typing) { _, t in if t { geo.pinned = true } }   // typing keeps the island open
                    Button { m.toggleVoice() } label: {
                        VoiceOrb(levels: m.levels, phase: m.voicePhase, size: 28)
                    }.buttonStyle(.plain).help(m.voiceStatus)
                        .accessibilityLabel(m.voiceOn ? "Stop listening" : "Start listening")
                }
                HStack(spacing: 6) {
                    Text(m.voiceError.flatMap { m.voiceOn ? nil : (m.voiceRecovery?.message ?? $0) } ?? "Voice: \(m.voiceStatus)")
                        .font(.system(size: 10)).lineLimit(2)
                        .foregroundStyle(m.voiceError != nil && !m.voiceOn ? T.danger : T.muted)
                    if m.voiceError != nil && !m.voiceOn {
                        Button(VoiceRecoveryUI.title(m.voiceRecovery)) { m.performVoiceRecovery() }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .semibold)).foregroundStyle(T.amber)
                    }
                }
            }
        }.foregroundStyle(T.pearl)
    }

    func tabButton(_ title: String, _ t: Tab) -> some View {
        Button(title) { withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : T.pane) { tab = t; path = [] } }
            .buttonStyle(.plain).foregroundStyle(tab == t ? T.pearl : T.muted)
            .overlay(alignment: .bottom) {
                if tab == t { Capsule().fill(T.pearl).frame(height: 1.5).offset(y: 4).matchedGeometryEffect(id: "miniTab", in: miniNS) }
            }
    }

    @ViewBuilder var chat: some View {
        Text(m.current?.title ?? "").font(T.caption).foregroundStyle(T.muted).lineLimit(1)
        if (m.current?.messages.isEmpty ?? true) && m.streamingText == nil && !m.busy {
            VStack(spacing: 7) {
                Spacer(minLength: 24)
                Image(systemName: "sparkles").font(.system(size: 20, weight: .light)).foregroundStyle(T.amber.opacity(0.9))
                Text("Ready when you are").font(.system(size: 12, weight: .medium)).foregroundStyle(T.pearl.opacity(0.86))
                Text("Ask a question or give Thozha a task").font(.system(size: 10)).foregroundStyle(T.muted)
                Spacer(minLength: 24)
            }.frame(maxWidth: .infinity, minHeight: 160)
        } else {
            ForEach((m.current?.messages ?? []).suffix(30)) { msg in
                Text(msg.text).font(.system(size: 12)).textSelection(.enabled)
                    .foregroundStyle(msg.role == .user ? T.pearl : (msg.role == .task ? T.amber : T.pearl.opacity(0.78)))
                    .padding(.horizontal, msg.role == .user ? 9 : 0).padding(.vertical, msg.role == .user ? 5 : 0)
                    .background(msg.role == .user ? T.graphite2 : .clear, in: RoundedRectangle(cornerRadius: 9))
                    .frame(maxWidth: .infinity, alignment: msg.role == .user ? .trailing : .leading)
            }
        }
        if let s = m.streamingText { Text(s).font(.system(size: 12)).foregroundStyle(T.pearl.opacity(0.78)) }
        else if m.busy { ThinkingDots() }
    }

    @ViewBuilder var conversations: some View {
        Button { m.newConversation(); tab = .chat } label: { Label("New conversation", systemImage: "plus") }
            .buttonStyle(.plain).foregroundStyle(T.amber).font(.system(size: 12))
        ForEach(m.conversations.active.prefix(30)) { c in
            Button { m.select(c.id); tab = .chat } label: {
                HStack {
                    Circle().fill(c.id == m.currentID ? T.amber : .clear).frame(width: 5, height: 5)
                    Text(c.title).lineLimit(1).truncationMode(.tail).font(.system(size: 12))
                    Spacer()
                    Text(c.updated, style: .relative).font(.system(size: 10)).foregroundStyle(T.muted)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder var activity: some View {
        let _ = m.revision
        if let id = path.last, let t = m.tasks.get(id) {
            Button { path.removeLast() } label: { Label("Back", systemImage: "chevron.left") }
                .buttonStyle(.plain).foregroundStyle(T.amber).font(.system(size: 11))
            HStack { Circle().fill(stateColour(t.state.rawValue)).frame(width: 6, height: 6)
                Text("\(t.role) · \(t.state.rawValue)").font(T.caption).foregroundStyle(stateColour(t.state.rawValue)) }
            .animation(nil, value: path)
            Text(t.objective).font(.system(size: 12, weight: .semibold)).lineLimit(4)
            if t.conversationID != m.currentID, let c = m.conversations.get(t.conversationID) {
                Text("↳ \(c.title)").font(.system(size: 10)).foregroundStyle(T.muted).lineLimit(1)
            }
            HStack(spacing: 8) {
                if t.state == .running && t.role == "supervisor" { Button("Pause") { m.pause(t.id) }.buttonStyle(PearlButton()) }
                if t.role == "supervisor" && t.resumable && [.paused, .queued].contains(t.state) {
                    Button("Resume") { m.resume(t.id) }.buttonStyle(PearlButton())
                }
                if !t.state.isTerminal { Button("Cancel") { m.cancel(t.id) }.buttonStyle(PearlButton()) }
            }
            let kids = m.tasks.children(of: id)
            if !kids.isEmpty { Text("AGENTS").font(.system(size: 9, weight: .bold)).foregroundStyle(T.muted) }
            ForEach(kids) { c in taskRow(c) }
            if !t.events.isEmpty { Text("EVENTS").font(.system(size: 9, weight: .bold)).foregroundStyle(T.muted) }
            ForEach(Array(t.events.suffix(12).enumerated()), id: \.offset) { _, e in
                Text("\(e.kind) · \(e.detail)").font(.system(size: 10, design: .monospaced)).foregroundStyle(T.muted).lineLimit(2)
            }
            if let r = t.result { Text("RESULT").font(.system(size: 9, weight: .bold)).foregroundStyle(T.muted)
                Text(r).font(.system(size: 11)).foregroundStyle(T.pearl.opacity(0.85)).textSelection(.enabled) }
            ForEach(t.artifacts, id: \.self) { a in
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a)]) } label: {
                    Label((a as NSString).lastPathComponent, systemImage: "doc") }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(T.amber)
            }
        } else {
            let ts = Array(m.tasks.all.filter { $0.parentID == nil }.sorted { $0.created > $1.created }.prefix(25))
            if ts.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "sparkle").font(.system(size: 16, weight: .light)).foregroundStyle(T.muted)
                    Text("No background tasks").font(.system(size: 11, weight: .medium))
                    Text("Ask Thozha to research or do something and it appears here.").font(.system(size: 10)).foregroundStyle(T.muted).multilineTextAlignment(.center)
                }.frame(maxWidth: .infinity, minHeight: 120)
            }
            ForEach(ts) { t in taskRow(t) }
        }
    }

    func taskRow(_ t: TaskRecord) -> some View {
        Button { path.append(t.id) } label: {
            HStack(spacing: 8) {
                Circle().fill(stateColour(t.state.rawValue)).frame(width: 6, height: 6)
                Text(t.objective).lineLimit(1).font(.system(size: 12))
                Spacer()
                Text(t.state.rawValue).font(.system(size: 10)).foregroundStyle(T.muted)
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(T.muted)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// Contextual card shown by the island for real task outcomes and approvals.
struct IslandNoticeCard: View {
    let notice: IslandNotice
    let approvable: Bool
    let approve: () -> Void, deny: () -> Void, open: () -> Void, dismiss: () -> Void
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle().fill(tint.opacity(0.16)).frame(width: 30, height: 30)
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
                    .scaleEffect(appeared || reduceMotion ? 1 : 0.4)
                // Completion: a single ring settles outward once (not a loop).
                if notice.kind == .completed && !reduceMotion {
                    Circle().stroke(tint.opacity(appeared ? 0 : 0.6), lineWidth: 1.5)
                        .frame(width: 30, height: 30).scaleEffect(appeared ? 1.6 : 0.9)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                Text(notice.detail).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.62)).lineLimit(2)
            }
            Spacer(minLength: 4)
            if notice.kind == .approval && approvable {
                Button("Deny", action: deny).buttonStyle(IslandPill(prominent: false)).keyboardShortcut(.cancelAction)
                Button("Approve once", action: approve).buttonStyle(IslandPill(prominent: true))
            } else if notice.kind == .failed {
                Button("Review", action: open).buttonStyle(IslandPill(prominent: false))
            }
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.45)).accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 12)
        .environment(\.colorScheme, .dark)
        .onAppear { withAnimation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.62)) { appeared = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(kindLabel): \(notice.title)")
    }
    var kindLabel: String { switch notice.kind { case .approval: "Approval needed"; case .completed: "Completed"; case .failed: "Needs attention"; case .cancelled: "Cancelled" } }
    var symbol: String { switch notice.kind { case .approval: "hand.raised.fill"; case .completed: "checkmark"; case .failed: "exclamationmark"; case .cancelled: "xmark" } }
    var tint: Color { switch notice.kind { case .approval: Color(red: 1, green: 0.72, blue: 0.3); case .completed: Color(red: 0.55, green: 0.85, blue: 0.62); case .failed: Color(red: 1, green: 0.42, blue: 0.38); case .cancelled: .white.opacity(0.6) } }
}

struct IslandPill: ButtonStyle {
    let prominent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10.5, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(prominent ? Color.black : Color.white)
            .background(prominent ? Color.white : Color.white.opacity(0.12), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

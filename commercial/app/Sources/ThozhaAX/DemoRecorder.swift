import AppKit
import ApplicationServices
import ThozhaCore

/// Teach Mode capture (spec F-LEARN). Only runs after explicit user start.
/// Records *semantic* events: the Accessibility element under each click
/// (role + label), menu selections, and the fact that text was typed into a
/// field — never the typed characters, never coordinates, never screenshots.
@MainActor
public final class DemoRecorder {
    public private(set) var events: [DemoEvent] = []
    public private(set) var recording = false
    private var mouse: Any?
    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    public init() {}

    public func start() {
        guard !recording, AXIsProcessTrusted() else { return }
        events = []; recording = true
        mouse = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] e in
            let p = NSEvent.mouseLocation
            Task { @MainActor in self?.click(at: p) }
            _ = e
        }
    }

    @discardableResult
    public func stop() -> [DemoEvent] {
        if let m = mouse { NSEvent.removeMonitor(m) }
        mouse = nil; recording = false
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        observer = nil; observedPID = 0
        return events
    }

    private func click(at cocoa: NSPoint) {
        guard recording, let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPID else { return }
        watchMenus(front.processIdentifier)
        // Cocoa (bottom-left) → AX global (top-left).
        let h = NSScreen.screens.first?.frame.height ?? 0
        let sys = AXUIElementCreateSystemWide()
        var el: AXUIElement?
        guard AXUIElementCopyElementAtPosition(sys, Float(cocoa.x), Float(h - cocoa.y), &el) == .success, let e = el else { return }
        let role: String = AXEnvironment.attr(e, kAXRoleAttribute) ?? ""
        if role == "AXMenuItem" || role == "AXMenuBarItem" { return }   // captured via notification
        let label = [AXEnvironment.attr(e, kAXTitleAttribute) as String?, AXEnvironment.attr(e, kAXDescriptionAttribute)]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        if role == "AXTextField" || role == "AXTextArea" { return }
        guard !label.isEmpty else { return }
        events.append(DemoEvent(app: front.localizedName ?? "", action: "press", target: label))
    }

    private func watchMenus(_ pid: pid_t) {
        guard pid != observedPID else { return }
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode) }
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, element, _, refcon in
            guard let refcon else { return }
            let me = Unmanaged<DemoRecorder>.fromOpaque(refcon).takeUnretainedValue()
            let path = DemoRecorder.menuPath(element)
            Task { @MainActor in me.menuChosen(path) }
        }
        guard AXObserverCreate(pid, cb, &obs) == .success, let o = obs else { return }
        AXObserverAddNotification(o, AXUIElementCreateApplication(pid), kAXMenuItemSelectedNotification as CFString,
                                  Unmanaged.passUnretained(self).toOpaque())
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .defaultMode)
        observer = o; observedPID = pid
    }

    nonisolated static func menuPath(_ e: AXUIElement) -> [String] {
        var path: [String] = []; var cur: AXUIElement? = e
        for _ in 0..<6 {
            guard let c = cur else { break }
            let role: String = AXEnvironment.attr(c, kAXRoleAttribute) ?? ""
            if role == "AXMenuItem" || role == "AXMenuBarItem", let t: String = AXEnvironment.attr(c, kAXTitleAttribute), !t.isEmpty { path.insert(t, at: 0) }
            if role == "AXMenuBar" { break }
            cur = AXEnvironment.attr(c, kAXParentAttribute)
        }
        return path
    }

    private func menuChosen(_ path: [String]) {
        guard recording, path.count >= 2, let app = NSWorkspace.shared.frontmostApplication?.localizedName else { return }
        events.append(DemoEvent(app: app, action: "menu", target: path.joined(separator: " > ")))
    }
}

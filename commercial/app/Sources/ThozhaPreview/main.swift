import SwiftUI
import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    var island: IslandController?
    var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Thozha Preview"; w.titlebarAppearsTransparent = true; w.backgroundColor = .black
        w.contentView = NSHostingView(rootView: Workspace().environmentObject(model))
        w.center(); w.isReleasedWhenClosed = false; w.makeKeyAndOrderFront(nil)
        window = w
        if ProcessInfo.processInfo.environment["THOZHA_NO_ISLAND"] == nil {
            island = IslandController(model: model); island?.show()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil); return true
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}

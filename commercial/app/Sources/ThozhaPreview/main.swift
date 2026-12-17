import SwiftUI
import AppKit
import ThozhaCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: AppModel
    override init() {
        let isolatedCustomerUIFixture = CommandLine.arguments.contains("--customer-ui-fixture")
            && ProcessInfo.processInfo.environment["THOZHA_ENABLE_CUSTOMER_UI_FIXTURE"] == "1"
            || ProcessInfo.processInfo.environment["THOZHA_CUSTOMER_UI_FIXTURE_LAUNCH"] == "1"
                && ProcessInfo.processInfo.environment["THOZHA_ENABLE_CUSTOMER_UI_FIXTURE"] == "1"
        if isolatedCustomerUIFixture {
            model = AppModel(paths: AppPaths.default(), secrets: MemorySecretStore(), offlineFixture: true)
        } else if CommandLine.arguments.contains("--offline-smoke") || CommandLine.arguments.contains("--ui-lifecycle-smoke") || CommandLine.arguments.contains("--browser-integration") {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-app-smoke-\(UUID().uuidString)")
            model = AppModel(paths: AppPaths(root: root), secrets: MemorySecretStore(), offlineFixture: true)
        } else if CommandLine.arguments.contains("--browser-dia-acceptance") {
            let paths = AppPaths.default()
            let (store, mode) = CredentialBackend.make(paths: paths)
            model = AppModel(paths: paths, secrets: store)
            model.credentialMode = mode
        } else if CommandLine.arguments.contains("--selftest") {
            let realPaths = AppPaths.default()
            let (store, mode) = CredentialBackend.make(paths: realPaths)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-selftest-profile-\(UUID().uuidString)")
            model = AppModel(paths: AppPaths(root: root), secrets: store, offlineFixture: true)
            model.credentialMode = mode
        } else {
            let paths = AppPaths.default()
            let (store, mode) = CredentialBackend.make(paths: paths)
            model = AppModel(paths: paths, secrets: store)
            model.credentialMode = mode
        }
        super.init()
    }
    var island: IslandController?
    var window: NSWindow?

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.mainMenu = Self.buildMainMenu()
        WorkspaceLedger.shared.persistURL = AppPaths.default().root.appendingPathComponent("workspace-plan.json")
        WorkspaceLedger.shared.restoreFromDisk()
        if CommandLine.arguments.contains("--offline-smoke") {
            SelfTest.offline(model: model); return
        }
        if CommandLine.arguments.contains("--browser-dia-acceptance") {
            let m = model; Task { @MainActor in await SelfTest.browserDiaAcceptance(model: m) }; return
        }
        if CommandLine.arguments.contains("--selftest") {
            let m = model; Task { @MainActor in await SelfTest.run(model: m) }; return
        }
        // Deep link for support: reopen the setup flow at Permissions without touching
        // conversations, keys or preferences. Used by Repair Setup documentation and tests.
        model.observePermissionRecovery()
        if CommandLine.arguments.contains("--repair-setup") { model.repairSetup() }
        if CommandLine.arguments.contains("--browser-acceptance-headless") {
            // Explicit Preview-only local acceptance mode: keep the task/native
            // bridge alive without opening a window, activating another app,
            // or enabling the microphone.
            NSApp.setActivationPolicy(.accessory)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 740),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "Thozha Preview"; w.titlebarAppearsTransparent = true; w.titleVisibility = .hidden
        w.backgroundColor = .black
        w.contentView = NSHostingView(rootView: Workspace().environmentObject(model))
        w.center(); w.isReleasedWhenClosed = false; w.makeKeyAndOrderFront(nil)
        window = w
        if ProcessInfo.processInfo.environment["THOZHA_NO_ISLAND"] == nil {
            island = IslandController(model: model); island?.show()
        }
        NSApp.activate(ignoringOtherApps: true)
        if CommandLine.arguments.contains("--ui-lifecycle-smoke") {
            Task { @MainActor in await SelfTest.uiLifecycle(model: model, window: w, island: island) }
        } else if CommandLine.arguments.contains("--browser-integration") {
            Task { @MainActor in await SelfTest.browserIntegration(model: model) }
        } else {
            // Lets local acceptance use the user's existing provider settings
            // and output-only voice previews without opening the microphone.
            if !CommandLine.arguments.contains("--no-auto-listen") { model.autoStartVoiceIfEnabled() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Beta2Runtime.shared.shutdown()
        model.nativeMessagingServer?.stop()
        model.browserAcceptanceAuthorization?.revoke()
        model.stopPreview()
        if model.micTesting { model.toggleMicTest() }
        model.stopVoice()
        island?.stop()
        PointerBridge.shared.stop()
    }

    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if CommandLine.arguments.contains("--browser-acceptance-headless") { return false }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Standard menus. Without an Edit menu, AppKit has no key-equivalent route
    /// for ⌘V/⌘C/⌘X/⌘A/⌘Z, so text fields could not be pasted into.
    static func buildMainMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let host = NSMenuItem(); let m = NSMenu(title: title)
            items.forEach(m.addItem); host.submenu = m; main.addItem(host)
        }
        func item(_ t: String, _ a: Selector?, _ k: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.keyEquivalentModifierMask = mods; return i
        }
        sub("Thozha Preview", [
            item("About Thozha Preview", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Hide Thozha Preview", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            .separator(),
            item("Quit Thozha Preview", #selector(NSApplication.terminate(_:)), "q"),
        ])
        sub("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        sub("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return main
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(CommandLine.arguments.contains("--browser-acceptance-headless") ? .accessory : .regular)
    withExtendedLifetime(delegate) { app.run() }
}

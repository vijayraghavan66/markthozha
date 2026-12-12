import AppKit
import ScreenCaptureKit
import ThozhaCore
import ThozhaAX

/// Authorized, one-off screen understanding. A capture is taken only when the user
/// asks, encoded in memory, sent for a single vision request and discarded. Nothing
/// is written to disk and there is no continuous watching.
enum ScreenVision {
    static func capabilities(visionAvailable: Bool) -> ScreenCapabilities {
        ScreenCapabilities(accessibility: AXEnvironment.trusted,
                           screenRecording: CGPreflightScreenCaptureAccess(),
                           frontmostApp: NSWorkspace.shared.frontmostApplication?.localizedName,
                           visionAvailable: visionAvailable)
    }

    enum VisionError: Error, CustomStringConvertible {
        case permission, noDisplay, encode, sensitive(String)
        var description: String {
            switch self {
            case .sensitive(let a): "\(a) is excluded from screen observation for privacy, so nothing was captured"
            case .permission: "Screen Recording permission is not granted to Thozha Preview"
            case .noDisplay: "No display is available to capture"
            case .encode: "The screen capture could not be encoded"
            }
        }
    }

    /// Main display, scaled to at most `maxWidth` points, JPEG in memory. Thozha's own
    /// windows (island, workspace, pointer) are excluded so it describes the user's screen.
    enum CaptureScope: String { case frontApp = "front app only", display = "full display (explicitly requested)" }

    /// Scope from the user's words: the whole display only when they say "screen"/"everything";
    /// otherwise only the app they are using.
    static func scope(for question: String) -> CaptureScope {
        let l = question.lowercased()
        return ["my screen", "the screen", "whole screen", "entire screen", "everything", "all windows", "display"].contains(where: l.contains) ? .display : .frontApp
    }

    /// Captures in memory only. Thozha's windows and sensitive apps (password managers, mail,
    /// chat, terminals, IDEs, user exclusions) are always excluded at the source.
    static func captureJPEG(maxWidth: Int = 1600, scope: CaptureScope = .frontApp) async throws -> (Data, excluded: [String]) {
        guard CGPreflightScreenCaptureAccess() else { throw VisionError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else { throw VisionError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let excluded = content.applications.filter { a in
            a.processID == me || a.bundleIdentifier.hasPrefix("com.vijayraghavan.thozha")
                || ObservationPolicy.isSensitiveApp(a.applicationName)
                || (scope == .frontApp && a.processID != frontPID)
        }
        if scope == .frontApp, let f = NSWorkspace.shared.frontmostApplication?.localizedName, ObservationPolicy.isSensitiveApp(f) {
            throw VisionError.sensitive(f)
        }
        let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
        let names = Array(Set(excluded.filter { ObservationPolicy.isSensitiveApp($0.applicationName) }.map(\.applicationName))).sorted()
        let cfg = SCStreamConfiguration()
        let scale = min(1.0, Double(maxWidth) / Double(display.width))
        cfg.width = Int(Double(display.width) * scale); cfg.height = Int(Double(display.height) * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { throw VisionError.encode }
        return (data, names)
    }
}

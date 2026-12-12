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
        case permission, noDisplay, encode
        var description: String {
            switch self {
            case .permission: "Screen Recording permission is not granted to Thozha Preview"
            case .noDisplay: "No display is available to capture"
            case .encode: "The screen capture could not be encoded"
            }
        }
    }

    /// Main display, scaled to at most `maxWidth` points, JPEG in memory. Thozha's own
    /// windows (island, workspace, pointer) are excluded so it describes the user's screen.
    static func captureJPEG(maxWidth: Int = 1600) async throws -> Data {
        guard CGPreflightScreenCaptureAccess() else { throw VisionError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else { throw VisionError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let own = content.applications.filter { $0.processID == me || $0.bundleIdentifier.hasPrefix("com.vijayraghavan.thozha") }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        let scale = min(1.0, Double(maxWidth) / Double(display.width))
        cfg.width = Int(Double(display.width) * scale); cfg.height = Int(Double(display.height) * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else { throw VisionError.encode }
        return data
    }
}

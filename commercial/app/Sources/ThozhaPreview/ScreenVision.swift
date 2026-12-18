import Vision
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
        case permission, noDisplay, encode, sensitive(String), noWindow(String)
        var description: String {
            switch self {
            case .noWindow(let a): "\(a) has no ordinary window on screen (it may be showing only the Desktop, minimized, or on another Space)"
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

    /// One window of one (non-sensitive) app, for visual grounding. Returns the JPEG and the
    /// window's global frame in points (top-left origin), so model boxes map back to the screen.
    static func captureWindow(app: String) async throws -> (Data, bounds: CGRect) {
        let r = try await captureWindowIdentified(app: app); return (r.0, r.bounds)
    }

    /// Current global frame of a window by ID, or nil if it is gone/off-screen.
    static func liveFrame(windowID: CGWindowID) -> CGRect? {
        guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let w = info.first, let b = w[kCGWindowBounds as String] as? [String: CGFloat],
              (w[kCGWindowIsOnscreen as String] as? Bool) ?? true else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }

    /// Same as captureWindow, plus the window identity and owning pid for freshness checks.
    static func captureWindowIdentified(app: String) async throws -> (Data, bounds: CGRect, windowID: CGWindowID, pid: pid_t) {
        guard CGPreflightScreenCaptureAccess() else { throw VisionError.permission }
        guard !ObservationPolicy.isSensitiveApp(app) else { throw VisionError.sensitive(app) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let wins = content.windows.filter { $0.owningApplication?.applicationName.caseInsensitiveCompare(app) == .orderedSame
            && $0.windowLayer == 0 && $0.frame.width > 120 && $0.frame.height > 80 }
        // Windows are front-to-back; the first normal-layer window is the one the user sees.
        // Root cause of "no display available … in Finder": an app with no ordinary on-screen
        // window (Finder showing only the Desktop, a windowless or minimized app) was reported as
        // a missing display. It is a distinct, recoverable observation case.
        guard let w = wins.first else { throw VisionError.noWindow(app) }
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        let scale = min(2.0, 1600 / max(w.frame.width, 1))
        cfg.width = Int(w.frame.width * scale); cfg.height = Int(w.frame.height * scale)
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { throw VisionError.encode }
        return (data, w.frame, w.windowID, w.owningApplication?.processID ?? 0)
    }

    /// Captures exactly one caller-owned fixture window. This path never chooses
    /// the frontmost app or captures another app's content.
    static func captureWindowIdentified(windowID: CGWindowID, ownerPID: pid_t) async throws -> (Data, bounds: CGRect) {
        guard CGPreflightScreenCaptureAccess() else { throw VisionError.permission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }),
              window.owningApplication?.processID == ownerPID,
              ownerPID == ProcessInfo.processInfo.processIdentifier,
              window.windowLayer == 0, window.frame.width > 20, window.frame.height > 20 else {
            throw VisionError.noWindow("Thozha setup fixture")
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let cfg = SCStreamConfiguration()
        cfg.width = max(1, Int(window.frame.width * 2)); cfg.height = max(1, Int(window.frame.height * 2))
        cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw VisionError.encode
        }
        return (data, window.frame)
    }
}

extension ScreenVision {
    /// Mean absolute per-channel difference (0…1) of the same normalized box (0…1000, [ymin,xmin,ymax,xmax])
    /// in two captures of the same window, on a 24×24 thumbnail. Used as target identity for
    /// unlabeled visual controls: the pixels the model grounded must still be there.
    static func regionDifference(_ a: Data, _ b: Data, box: [Double]) -> Double? {
        func thumb(_ d: Data) -> [UInt8]? {
            guard let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            let W = Double(img.width), H = Double(img.height)
            let r = CGRect(x: box[1] / 1000 * W, y: box[0] / 1000 * H, width: (box[3] - box[1]) / 1000 * W, height: (box[2] - box[0]) / 1000 * H).integral
            guard r.width >= 2, r.height >= 2, let crop = img.cropping(to: r) else { return nil }
            var px = [UInt8](repeating: 0, count: 24 * 24 * 4)
            guard let ctx = CGContext(data: &px, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.interpolationQuality = .medium
            ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 24, height: 24))
            return px
        }
        guard let x = thumb(a), let y = thumb(b) else { return nil }
        var sum = 0.0
        for i in stride(from: 0, to: x.count, by: 4) { for c in 0..<3 { sum += abs(Double(x[i + c]) - Double(y[i + c])) } }
        return sum / Double(24 * 24 * 3 * 255)
    }
}

extension ScreenVision {
    /// On-device Apple Vision OCR over a captured window JPEG. Nothing leaves the Mac.
    /// Boxes are returned in the vision model's 0-1000 [ymin,xmin,ymax,xmax] convention.
    static func localOCR(_ jpeg: Data) -> [OCRGrounding.Line] {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return [] }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: image).perform([req])) != nil else { return [] }
        return (req.results ?? []).compactMap { o in
            guard let top = o.topCandidates(1).first else { return nil }
            let b = o.boundingBox
            return OCRGrounding.Line(text: top.string,
                                     box: [(1 - b.maxY) * 1000, b.minX * 1000, (1 - b.minY) * 1000, b.maxX * 1000],
                                     confidence: top.confidence)
        }
    }
}

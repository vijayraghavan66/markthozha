import AppKit
import ScreenCaptureKit
import Vision
import ThozhaCore

/// Grounding capture + local OCR. Frames stay in memory, exclude Thozha and sensitive apps,
/// and are capped at a 1280 px long edge (Freefall mapping) to keep inference cheap on 16 GB Macs.
public enum Beta2Screen {
    public enum CaptureError: Error, CustomStringConvertible {
        case permission, noDisplay, sensitive(String), encode
        public var description: String {
            switch self {
            case .permission: "Screen Recording permission is not granted."
            case .noDisplay: "No display is available."
            case .sensitive(let a): "\(a) is excluded from screen observation for privacy."
            case .encode: "The capture could not be encoded."
            }
        }
    }

    /// Display under the pointer (multi-monitor aware), else main.
    public static func activeDisplay() -> DisplayGeometry {
        Displays.containing(Displays.pointer) ?? Displays.main
    }

    public static func capture(display: DisplayGeometry = activeDisplay()) async throws -> (GroundingFrame, CGImage) {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.permission }
        if let front = NSWorkspace.shared.frontmostApplication?.localizedName, ObservationPolicy.isSensitiveApp(front) {
            throw CaptureError.sensitive(front)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == display.id }) else { throw CaptureError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let excluded = content.applications.filter {
            $0.processID == me || $0.bundleIdentifier.hasPrefix("com.vijayraghavan.thozha") || ObservationPolicy.isSensitiveApp($0.applicationName)
        }
        let mapping = Displays.mapping(for: display)
        let cfg = SCStreamConfiguration()
        cfg.width = mapping.shotW; cfg.height = mapping.shotH; cfg.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: d, excludingApplications: excluded, exceptingWindows: []),
                                                               configuration: cfg)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.7]) else {
            throw CaptureError.encode
        }
        return (GroundingFrame(jpeg: jpeg, mapping: mapping, contentSignature: signature(image)), image)
    }

    /// Freefall FrameGate luma grid hashed to one Int for stale-screen detection.
    public static func signature(_ image: CGImage) -> Int {
        guard let data = image.dataProvider?.data, let ptr = CFDataGetBytePtr(data), image.bitsPerPixel == 32 else { return 0 }
        let grid = FrameGate.grid(bytes: ptr, width: image.width, height: image.height, bytesPerRow: image.bytesPerRow)
        // Quantize to ignore sub-threshold noise, matching FrameGate's default threshold.
        var h = Hasher(); for v in grid { h.combine(v / 8) }
        return h.finalize()
    }

    public struct OCRLine: Sendable { public var text: String; public var center: (x: Double, y: Double); public var confidence: Float }

    /// Apple Vision OCR (on-device). Coordinates returned in global points via the frame mapping.
    public static func ocr(_ image: CGImage, mapping: Mapping) throws -> [OCRLine] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let b = obs.boundingBox // normalized, origin bottom-left
            let px = (b.midX) * Double(mapping.shotW), py = (1 - b.midY) * Double(mapping.shotH)
            return OCRLine(text: SensitiveContentFilter.scrub(top.string), center: mapping.toGlobal(px, py), confidence: top.confidence)
        }
    }
}

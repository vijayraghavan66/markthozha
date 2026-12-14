import Foundation
import CoreGraphics

/// Pure Dynamic Island geometry shared by rendering and deterministic tests.
/// Coordinates use AppKit's screen space (origin at lower-left).
public enum IslandLayout {
    public static let fallbackNotch = CGSize(width: 184, height: 32)
    public static let expanded = CGSize(width: 520, height: 380)
    public static let wing: CGFloat = 34

    public static func notch(screen: CGRect, leftSafeArea: CGRect?, rightSafeArea: CGRect?, topInset: CGFloat) -> CGRect {
        if let leftSafeArea, let rightSafeArea {
            let width = rightSafeArea.minX - leftSafeArea.maxX
            if width > 0, topInset > 0 {
                return CGRect(x: screen.minX + leftSafeArea.maxX, y: screen.maxY - topInset,
                             width: width, height: topInset)
            }
        }
        return CGRect(x: screen.midX - fallbackNotch.width / 2, y: screen.maxY - fallbackNotch.height,
                      width: fallbackNotch.width, height: fallbackNotch.height)
    }

    /// Window bounds include transparent overscan so SwiftUI shadows around the
    /// Island are not clipped at the content/window edge. Visible content stays
    /// aligned to the physical notch.
    public static func panel(screen: CGRect, notch: CGRect, size: CGSize, overscan: CGFloat = 0) -> CGRect {
        CGRect(x: notch.midX - size.width / 2 - overscan,
               y: screen.maxY - size.height - overscan,
               width: size.width + 2 * overscan,
               height: size.height + 2 * overscan)
    }

    public static func visibleRect(panel: CGRect, visibleSize: CGSize, padding: CGFloat, overscan: CGFloat = 0) -> CGRect {
        CGRect(x: panel.midX - visibleSize.width / 2 - padding,
               y: panel.maxY - overscan - visibleSize.height - padding,
               width: visibleSize.width + 2 * padding,
               height: visibleSize.height + padding)
    }

    /// Both indicators share the same symmetric extension, so simultaneous
    /// thinking and agent work does not resize the Island a second time.
    public static func indicatorExtension(thinking: Bool, working: Bool, approvalRequired: Bool = false,
                                           terminalOutcome: Bool = false) -> CGFloat {
        thinking || working || approvalRequired || terminalOutcome ? wing * 2 : 0
    }

    /// Combines real mic/playback RMS with an independent task pulse. Activity
    /// remains visible when the microphone and speaker are silent.
    public static func glowLevel(audioPeak: Double, activity: Double, pulse: Double, intensity: Double) -> Double {
        let audio = min(1, sqrt(max(0, audioPeak)) * 2.4)
        let activityLevel = min(1, max(0, activity)) * (0.70 + 0.30 * min(1, max(0, pulse)))
        return min(1, max(audio, activityLevel) * min(1, max(0, intensity)))
    }

    /// Wing frames flank the physical notch and never overlap it. Extension is
    /// split symmetrically; callers center each indicator inside its returned wing.
    public static func wings(totalWidth: CGFloat, notchWidth: CGFloat, height: CGFloat) -> (left: CGRect, right: CGRect) {
        let extensionWidth = max(0, totalWidth - notchWidth)
        let wingWidth = extensionWidth / 2
        return (CGRect(x: 0, y: 0, width: wingWidth, height: height),
                CGRect(x: wingWidth + notchWidth, y: 0, width: wingWidth, height: height))
    }
}

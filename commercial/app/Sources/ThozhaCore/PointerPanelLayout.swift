import Foundation

/// Pure layout for Pointer's instruction panel in global Cocoa coordinates.
public enum PointerPanelLayout {
    public static func frame(size: CGSize, avoiding target: CGRect, anchor: CGPoint,
                             visibleFrame: CGRect, inset: CGFloat = 12, gap: CGFloat = 18) -> CGRect {
        let visible = visibleFrame.insetBy(dx: inset, dy: inset)
        func clamp(_ origin: CGFloat, lower: CGFloat, upper: CGFloat, extent: CGFloat) -> CGFloat {
            min(max(origin, lower), max(lower, upper - extent))
        }
        let candidates: [(CGRect, CGFloat)] = [
            (CGRect(x: target.midX - size.width / 2, y: target.minY - gap - size.height, width: size.width, height: size.height), target.minY - visible.minY),
            (CGRect(x: target.midX - size.width / 2, y: target.maxY + gap, width: size.width, height: size.height), visible.maxY - target.maxY),
            (CGRect(x: target.maxX + gap, y: target.midY - size.height / 2, width: size.width, height: size.height), visible.maxX - target.maxX),
            (CGRect(x: target.minX - gap - size.width, y: target.midY - size.height / 2, width: size.width, height: size.height), target.minX - visible.minX),
        ]
        for (candidate, _) in candidates.sorted(by: { $0.1 > $1.1 }) {
            var rect = candidate
            rect.origin.x = clamp(rect.minX, lower: visible.minX, upper: visible.maxX, extent: rect.width)
            rect.origin.y = clamp(rect.minY, lower: visible.minY, upper: visible.maxY, extent: rect.height)
            if !rect.intersects(target.insetBy(dx: -6, dy: -6)) { return rect }
        }
        return CGRect(x: visible.minX, y: visible.minY,
                      width: min(size.width, visible.width), height: min(size.height, visible.height))
    }
}

import Foundation

/// Pure layout for Pointer's instruction panel in global Cocoa coordinates.
public enum PointerPanelLayout {
    public static func frame(size: CGSize, avoiding target: CGRect, anchor: CGPoint,
                             visibleFrame: CGRect, inset: CGFloat = 12, gap: CGFloat = 18) -> CGRect? {
        let visible = visibleFrame.insetBy(dx: inset, dy: inset)
        let protectedTarget = target.insetBy(dx: -6, dy: -6)
        let zones: [(CGRect, CGFloat)] = [
            (CGRect(x: visible.minX, y: visible.minY, width: visible.width,
                    height: max(0, protectedTarget.minY - gap - visible.minY)), protectedTarget.minY - visible.minY),
            (CGRect(x: visible.minX, y: protectedTarget.maxY + gap, width: visible.width,
                    height: max(0, visible.maxY - protectedTarget.maxY - gap)), visible.maxY - protectedTarget.maxY),
            (CGRect(x: protectedTarget.maxX + gap, y: visible.minY,
                    width: max(0, visible.maxX - protectedTarget.maxX - gap), height: visible.height), visible.maxX - protectedTarget.maxX),
            (CGRect(x: visible.minX, y: visible.minY,
                    width: max(0, protectedTarget.minX - gap - visible.minX), height: visible.height), protectedTarget.minX - visible.minX),
        ]
        for (zone, _) in zones.sorted(by: { $0.1 > $1.1 }) where zone.width >= size.width && zone.height >= size.height {
            let rect = CGRect(x: zone.midX - size.width / 2, y: zone.midY - size.height / 2,
                              width: size.width, height: size.height)
            if !rect.intersects(protectedTarget), visible.contains(rect) { return rect }
        }
        // A panel that cannot fit beside the target is omitted; it must never cover it.
        return nil
    }
}

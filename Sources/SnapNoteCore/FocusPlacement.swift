import Foundation

/// AppKit screen coordinates. Keep the grab area reachable even when a monitor is removed.
public enum FocusPlacement {
    public static let size = CGSize(width: 366, height: 86)

    public static func frame(center: CGPoint, visible: CGRect, snap: Bool = true) -> CGRect {
        let safe = visible.insetBy(dx: 12, dy: 12)
        let w = min(size.width, max(1, safe.width))
        let h = min(size.height, max(1, safe.height))
        func aligned(_ proposed: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
            let value = min(max(proposed.rounded(), start), end)
            if snap && value - start < 18 { return start }
            if snap && end - value < 18 { return end }
            return value
        }
        return CGRect(x: aligned(center.x - w / 2, safe.minX, safe.maxX - w),
                      y: aligned(center.y - h / 2, safe.minY, safe.maxY - h),
                      width: w, height: h)
    }

    public static func destination(drop: CGPoint?, saved: CGRect?, parent: CGRect,
                                   screens: [CGRect]) -> CGRect {
        let home = screens.max { a, b in
            func overlap(_ screen: CGRect) -> CGFloat {
                let box = parent.intersection(screen)
                return box.isNull ? 0 : box.width * box.height
            }
            return overlap(a) < overlap(b)
        } ?? parent
        if let drop {
            return frame(center: drop, visible: screens.first { $0.contains(drop) } ?? home)
        }
        if let saved {
            let center = CGPoint(x: saved.midX, y: saved.midY)
            if let screen = screens.first(where: { $0.contains(center) }) {
                return frame(center: center, visible: screen)
            }
        }
        return frame(center: CGPoint(x: parent.midX, y: parent.maxY - size.height / 2), visible: home)
    }
}

import Foundation

/// Overlay coordinates are points, including on Retina displays. Keep the label on the display
/// that owns the hot spot. Choose the nearest clear side of the target, then clamp to the edges.
public enum CursorLayout {
    public static func local(_ point: CGPoint, origin: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: (point.x - origin.x) * scale, y: (point.y - origin.y) * scale)
    }

    public static func label(at point: CGPoint, size: CGSize, target: CGRect?, bounds: CGRect) -> CGRect? {
        guard bounds.contains(point), size.width > 0, size.height > 0 else { return nil }
        let safe = bounds.insetBy(dx: 8, dy: 8)
        guard size.width <= safe.width, size.height <= safe.height else { return nil }
        let pointer = CGRect(x: point.x - 6, y: point.y - 6, width: 34, height: 36)
        let avoid = (target?.intersection(bounds) ?? .null).union(pointer).insetBy(dx: -7, dy: -7)
        let x = min(max(safe.minX, point.x + 12), safe.maxX - size.width)
        let y = min(max(safe.minY, point.y - size.height / 2), safe.maxY - size.height)
        let candidates = [
            CGPoint(x: x, y: avoid.maxY),
            CGPoint(x: x, y: avoid.minY - size.height),
            CGPoint(x: avoid.maxX, y: y),
            CGPoint(x: avoid.minX - size.width, y: y)
        ].map { CGRect(origin: $0, size: size) }
        // For full-window controls leave the label out rather than hiding the target.
        return candidates.filter { safe.contains($0) }.min {
            hypot($0.midX - point.x, $0.midY - point.y) < hypot($1.midX - point.x, $1.midY - point.y)
        }
    }

    /// Use an arc with a stable direction. An interrupted move can resume at its presentation point.
    public static func position(from a: CGPoint, to b: CGPoint, fraction: CGFloat, bounds: CGRect) -> CGPoint {
        let t = max(0, min(1, fraction))
        let dx = b.x - a.x, dy = b.y - a.y
        let length = max(1, hypot(dx, dy))
        let bend = min(length * 0.16, 90) * (dx >= 0 ? -1 : 1)
        let control = CGPoint(x: min(bounds.maxX, max(bounds.minX, (a.x + b.x)/2 - dy / length * bend)),
                              y: min(bounds.maxY, max(bounds.minY, (a.y + b.y)/2 + dx / length * bend)))
        let u = 1 - t
        return CGPoint(x: u*u*a.x + 2*u*t*control.x + t*t*b.x, y: u*u*a.y + 2*u*t*control.y + t*t*b.y)
    }
}

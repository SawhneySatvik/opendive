import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// One physical display in the global Core Graphics coordinate space.
///
/// Conventions used throughout OpenDive:
/// - **Global points**: top-left origin at the main display's top-left corner, y grows downward.
///   This is the space used by `CGEvent`, `CGDisplayBounds` and the Accessibility API.
/// - **Pixels**: backing-store pixels (`points * scale`). ScreenCaptureKit delivers pixels.
/// - **Image space**: pixels of an image as sent to a model, after any resize.
/// - **AppKit space**: bottom-left origin relative to the main display (NSWindow/NSScreen).
public struct DisplayInfo: Codable, Sendable, Hashable {
    public var id: UInt32
    public var frame: CGRect
    public var scale: Double
    public var isMain: Bool

    public init(id: UInt32, frame: CGRect, scale: Double, isMain: Bool) {
        self.id = id
        self.frame = frame
        self.scale = scale
        self.isMain = isMain
    }

    public var pixelSize: CGSize {
        CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
    }
}

/// Maps between an image's pixel space (as seen by a model) and global screen points.
public struct ImageSpace: Codable, Sendable, Hashable {
    /// Size of the image as sent to the model, in image pixels.
    public var imageSize: CGSize
    /// Region of the desktop, in global points, that the image covers.
    public var screenRect: CGRect

    public init(imageSize: CGSize, screenRect: CGRect) {
        self.imageSize = imageSize
        self.screenRect = screenRect
    }

    public var pointsPerImagePixelX: Double { screenRect.width / max(imageSize.width, 1) }
    public var pointsPerImagePixelY: Double { screenRect.height / max(imageSize.height, 1) }

    /// Converts an image-space point to global points. Out-of-range inputs are clamped to the image.
    public func toScreen(_ p: CGPoint) -> CGPoint {
        let x = min(max(p.x, 0), imageSize.width - 1)
        let y = min(max(p.y, 0), imageSize.height - 1)
        return CGPoint(x: screenRect.minX + x * pointsPerImagePixelX,
                       y: screenRect.minY + y * pointsPerImagePixelY)
    }

    /// Whether an image-space point lies inside the image (before clamping).
    public func contains(imagePoint p: CGPoint) -> Bool {
        p.x >= 0 && p.y >= 0 && p.x < imageSize.width && p.y < imageSize.height
    }

    public func toImage(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - screenRect.minX) / pointsPerImagePixelX,
                y: (p.y - screenRect.minY) / pointsPerImagePixelY)
    }

    public func toScreen(_ r: CGRect) -> CGRect {
        let o = CGPoint(x: screenRect.minX + r.minX * pointsPerImagePixelX,
                        y: screenRect.minY + r.minY * pointsPerImagePixelY)
        return CGRect(x: o.x, y: o.y, width: r.width * pointsPerImagePixelX, height: r.height * pointsPerImagePixelY)
    }

    public func toImage(_ r: CGRect) -> CGRect {
        let o = toImage(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width / pointsPerImagePixelX, height: r.height / pointsPerImagePixelY)
    }
}

public enum CoordinateConversion {
    /// Converts a global (top-left origin) point to AppKit (bottom-left origin) coordinates.
    public static func globalToAppKit(_ p: CGPoint, mainDisplayHeight: Double) -> CGPoint {
        CGPoint(x: p.x, y: mainDisplayHeight - p.y)
    }

    public static func appKitToGlobal(_ p: CGPoint, mainDisplayHeight: Double) -> CGPoint {
        CGPoint(x: p.x, y: mainDisplayHeight - p.y)
    }

    public static func globalToAppKit(_ r: CGRect, mainDisplayHeight: Double) -> CGRect {
        CGRect(x: r.minX, y: mainDisplayHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func appKitToGlobal(_ r: CGRect, mainDisplayHeight: Double) -> CGRect {
        CGRect(x: r.minX, y: mainDisplayHeight - r.maxY, width: r.width, height: r.height)
    }

    /// Returns the display containing a global point, or nil when the point is off every display.
    public static func display(containing p: CGPoint, in displays: [DisplayInfo]) -> DisplayInfo? {
        displays.first { $0.frame.contains(p) }
    }

    /// Union of all display frames in global points.
    public static func desktopBounds(_ displays: [DisplayInfo]) -> CGRect {
        displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }
}

/// Image-size limits imposed by a model provider for images in a request.
public struct ImageLimits: Codable, Sendable, Hashable {
    public var maxLongEdge: Int
    /// Maximum visual tokens, computed as `ceil(w/patch) * ceil(h/patch)`; nil when the provider has no token cap.
    public var maxTokens: Int?
    public var patch: Int

    public init(maxLongEdge: Int, maxTokens: Int?, patch: Int = 28) {
        self.maxLongEdge = maxLongEdge
        self.maxTokens = maxTokens
        self.patch = patch
    }

    /// Claude 4.7 and later (including every `computer_toolset_20260801` model).
    public static let claudeHighRes = ImageLimits(maxLongEdge: 2576, maxTokens: 4784)
    /// Earlier Claude models.
    public static let claudeStandard = ImageLimits(maxLongEdge: 1568, maxTokens: 1568)
    /// Conservative default for providers without a documented token formula.
    public static let generic = ImageLimits(maxLongEdge: 2048, maxTokens: nil)
}

public enum ImageSizing {
    /// Visual tokens an image costs under a patch-based formula.
    public static func tokens(width: Int, height: Int, patch: Int = 28) -> Int {
        Int((Double(width) / Double(patch)).rounded(.up)) * Int((Double(height) / Double(patch)).rounded(.up))
    }

    /// Largest aspect-preserving size that fits both the long-edge and token limits.
    /// Port of the reference algorithm in Anthropic's vision-coordinates guide (banker's rounding).
    public static func fittedSize(width: Int, height: Int, limits: ImageLimits) -> (width: Int, height: Int) {
        func fits(_ w: Int, _ h: Int) -> Bool {
            let p = limits.patch
            let wCeil = Int((Double(w) / Double(p)).rounded(.up)) * p
            let hCeil = Int((Double(h) / Double(p)).rounded(.up)) * p
            guard wCeil <= limits.maxLongEdge, hCeil <= limits.maxLongEdge else { return false }
            if let maxTokens = limits.maxTokens {
                return tokens(width: w, height: h, patch: p) <= maxTokens
            }
            return true
        }
        if fits(width, height) { return (width, height) }
        if height > width {
            let r = fittedSize(width: height, height: width, limits: limits)
            return (r.height, r.width)
        }
        let aspect = Double(width) / Double(height)
        var lo = 1, hi = width
        while lo + 1 < hi {
            let mid = (lo + hi) / 2
            let h = max(Int((Double(mid) / aspect).rounded(.toNearestOrEven)), 1)
            if fits(mid, h) { lo = mid } else { hi = mid }
        }
        return (lo, max(Int((Double(lo) / aspect).rounded(.toNearestOrEven)), 1))
    }

    /// Chooses the model-input size for a capture: never larger than the provider limit, and
    /// optionally capped to a preferred long edge (smaller images = fewer tokens = lower latency).
    public static func modelInputSize(sourceWidth: Int, sourceHeight: Int, limits: ImageLimits,
                                      preferredLongEdge: Int?) -> (width: Int, height: Int) {
        var w = sourceWidth, h = sourceHeight
        if let pref = preferredLongEdge, max(w, h) > pref {
            let s = Double(pref) / Double(max(w, h))
            w = max(Int((Double(w) * s).rounded()), 1)
            h = max(Int((Double(h) * s).rounded()), 1)
        }
        return fittedSize(width: w, height: h, limits: limits)
    }
}

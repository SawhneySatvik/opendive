import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import OpenDiveCore

public enum ImageEncoding {
    public enum Format: String, Sendable { case jpeg, png }

    /// Resizes (high-quality interpolation) and encodes. JPEG is the default for model frames:
    /// 5–10× smaller than PNG for screen content, so it uploads faster.
    public static func encode(_ image: CGImage, size: (width: Int, height: Int), format: Format = .jpeg, quality: Double = 0.8) throws -> Data {
        let scaled = try resize(image, width: size.width, height: size.height)
        let data = NSMutableData()
        let type = (format == .jpeg ? UTType.jpeg : UTType.png).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { throw PlatformError("cannot create image destination") }
        let props: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(dest, scaled, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PlatformError("image encoding failed") }
        return data as Data
    }

    public static func resize(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        if image.width == width && image.height == height { return image }
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw PlatformError("cannot create context") }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = ctx.makeImage() else { throw PlatformError("resize failed") }
        return out
    }

    /// Area-averaged grayscale thumbnail used for change detection.
    public static func gray(_ image: CGImage, width: Int, height: Int) -> GrayImage? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? GrayImage(width: width, height: height, pixels: pixels) : nil
    }
}

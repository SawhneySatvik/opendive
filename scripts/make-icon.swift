// Finder icon using the same lens geometry as site/assets/lens.svg.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let c = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
        let ratio = CGFloat(side) / 1024
        c.scaleBy(x: ratio, y: ratio)
        let base = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                          cornerWidth: 184, cornerHeight: 184, transform: nil)
        let ink = CGColor(red: 0.105, green: 0.086, blue: 0.067, alpha: 1)
        c.saveGState()
        c.setShadow(offset: CGSize(width: 0, height: -14 * ratio), blur: 24 * ratio,
                    color: CGColor(gray: 0, alpha: 0.24))
        c.addPath(base)
        c.setFillColor(CGColor(red: 0.98, green: 0.945, blue: 0.86, alpha: 1))
        c.fillPath()
        c.restoreGState()
        c.translateBy(x: 512, y: 512)
        c.scaleBy(x: 11, y: -11)
        c.setStrokeColor(ink)
        c.setLineWidth(6.5)
        c.strokeEllipse(in: CGRect(x: -25, y: -25, width: 50, height: 50))
        let lens = CGRect(x: -13.5, y: -13.5, width: 27, height: 27)
        c.setFillColor(ink)
        c.fillEllipse(in: lens.offsetBy(dx: 2.8, dy: 2.8))
        c.setFillColor(CGColor(red: 0.94, green: 0.706, blue: 0.161, alpha: 1))
        c.fillEllipse(in: lens)
        let suffix = scale == 1 ? "" : "@2x"
        let file = folder.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: file)
    }
}

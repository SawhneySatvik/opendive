import Foundation
import CoreGraphics
import CoreText
import AppKit
import OpenDiveCore

/// Draws simulator state as a plausible macOS-like screenshot (windows, controls, text), so that
/// simulated runs pay real image-encoding costs and vision models can be tested without TCC.
public struct CGSimRenderer: SimRenderer {
    public var format: ImageEncoding.Format
    public init(format: ImageEncoding.Format = .jpeg) { self.format = format }

    public func render(_ s: DesktopState, size: CGSize, region: CGRect?, limits: ImageLimits, preferredLongEdge: Int?) throws -> EncodedImage {
        let screen = s.displays.first?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let area = region ?? screen
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PlatformError("cannot create render context")
        }
        let sx = size.width / area.width, sy = size.height / area.height
        // Flip to top-left origin in screen points.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: sx, y: -sy)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        ctx.setFillColor(CGColor(red: 0.24, green: 0.36, blue: 0.55, alpha: 1))
        ctx.fill(screen)
        // Menu bar.
        ctx.setFillColor(CGColor(gray: 0.96, alpha: 1))
        ctx.fill(CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 24))
        draw(s.frontmostApp?.name ?? "", at: CGPoint(x: 40, y: 5), size: 13, bold: true, in: ctx)
        for win in s.windows.reversed() {
            ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 24, color: CGColor(gray: 0, alpha: 0.35))
            ctx.setFillColor(CGColor(gray: 0.99, alpha: 1))
            ctx.addPath(CGPath(roundedRect: win.frame, cornerWidth: 10, cornerHeight: 10, transform: nil))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(CGColor(gray: 0.92, alpha: 1))
            ctx.fill(CGRect(x: win.frame.minX, y: win.frame.minY, width: win.frame.width, height: 28))
            for (i, c) in [CGColor(red: 1, green: 0.37, blue: 0.34, alpha: 1), CGColor(red: 1, green: 0.74, blue: 0.18, alpha: 1),
                           CGColor(red: 0.16, green: 0.78, blue: 0.25, alpha: 1)].enumerated() {
                ctx.setFillColor(c)
                ctx.fillEllipse(in: CGRect(x: win.frame.minX + 12 + CGFloat(i) * 20, y: win.frame.minY + 8, width: 12, height: 12))
            }
            draw(win.title, at: CGPoint(x: win.frame.midX - CGFloat(win.title.count) * 3.5, y: win.frame.minY + 7), size: 13, bold: true, in: ctx)
            for e in s.elements where e.window == (s.windows.firstIndex { $0.title == win.title && $0.frame == win.frame }) {
                guard let f = e.frame, f.height > 1 else { continue }
                drawElement(e, f, ctx)
            }
        }
        guard let img = ctx.makeImage() else { throw PlatformError("render failed") }
        let data = try ImageEncoding.encode(img, size: (w, h), format: format)
        return EncodedImage(data: data, mediaType: format == .jpeg ? "image/jpeg" : "image/png",
                            space: ImageSpace(imageSize: size, screenRect: area))
    }

    func drawElement(_ e: UIElementSnapshot, _ f: CGRect, _ ctx: CGContext) {
        let name = e.displayName
        switch e.role {
        case "AXButton", "AXPopUpButton":
            ctx.setFillColor(e.isEnabled ? CGColor(red: 0.0, green: 0.48, blue: 1, alpha: 1) : CGColor(gray: 0.8, alpha: 1))
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.fillPath()
            draw(e.role == "AXPopUpButton" ? "\(e.value ?? name) ▾" : name, at: CGPoint(x: f.minX + 10, y: f.minY + 7), size: 13, bold: false, in: ctx, white: e.isEnabled)
        case "AXTextField", "AXSearchField", "AXTextArea", "AXComboBox":
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.setStrokeColor(e.isFocused ? CGColor(red: 0, green: 0.48, blue: 1, alpha: 1) : CGColor(gray: 0.75, alpha: 1))
            ctx.setLineWidth(e.isFocused ? 2 : 1)
            ctx.addPath(CGPath(roundedRect: f, cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.drawPath(using: .fillStroke)
            let v = e.isSecure ? String(repeating: "•", count: 6) : (e.value ?? "")
            draw(v.isEmpty ? name : v, at: CGPoint(x: f.minX + 8, y: f.minY + 6), size: 13, bold: false, in: ctx, gray: v.isEmpty)
        case "AXCheckBox", "AXSwitch", "AXRadioButton":
            let box = CGRect(x: f.minX, y: f.minY + 3, width: 16, height: 16)
            ctx.setFillColor(e.isSelected ? CGColor(red: 0, green: 0.48, blue: 1, alpha: 1) : CGColor(gray: 1, alpha: 1))
            ctx.setStrokeColor(CGColor(gray: 0.6, alpha: 1))
            if e.role == "AXRadioButton" { ctx.addEllipse(in: box) } else { ctx.addPath(CGPath(roundedRect: box, cornerWidth: 4, cornerHeight: 4, transform: nil)) }
            ctx.drawPath(using: .fillStroke)
            draw(name, at: CGPoint(x: f.minX + 24, y: f.minY + 4), size: 13, bold: false, in: ctx)
        case "AXRow", "AXMenuItem", "AXTab":
            if e.isSelected {
                ctx.setFillColor(CGColor(red: 0, green: 0.48, blue: 1, alpha: 0.18))
                ctx.fill(f)
            }
            draw(name, at: CGPoint(x: f.minX + 6, y: f.minY + 4), size: 13, bold: e.role == "AXTab", in: ctx)
        case "AXStaticText":
            draw(e.value ?? name, at: CGPoint(x: f.minX, y: f.minY + 3), size: 13, bold: false, in: ctx)
        default:
            if !name.isEmpty { draw(name, at: CGPoint(x: f.minX, y: f.minY + 2), size: 11, bold: true, in: ctx, gray: true) }
        }
    }

    func draw(_ text: String, at p: CGPoint, size: CGFloat, bold: Bool, in ctx: CGContext, white: Bool = false, gray: Bool = false) {
        guard !text.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        // Fixed colors: the simulated desktop is always light, independent of the host appearance.
        let color: NSColor = white ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            : (gray ? NSColor(srgbRed: 0.45, green: 0.45, blue: 0.48, alpha: 1) : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1))
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let line = CTLineCreateWithAttributedString(attr)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: p.x, y: p.y + size)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

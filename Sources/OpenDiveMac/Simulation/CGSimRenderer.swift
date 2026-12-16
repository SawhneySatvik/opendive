import Foundation
import CoreGraphics
import CoreText
import AppKit
import OpenDiveCore

/// Draws simulator state as a believable macOS desktop (wallpaper, menu bar, windows, native-looking
/// controls), so simulated runs pay real image-encoding costs, vision models can be tested without
/// TCC, and the practice desktop reads clearly in the app and in demos. Element frames come from the
/// simulator unchanged; only their appearance is drawn here.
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
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        Paint.wallpaper(screen, ctx)
        Paint.menuBar(screen, app: s.frontmostApp?.name ?? "Finder", ctx)
        for (index, win) in s.windows.enumerated().reversed() {
            Paint.window(win, focused: index == 0, ctx)
            for e in s.elements where e.window == index {
                guard let f = e.frame, f.height > 1 else { continue }
                Paint.element(e, f, ctx)
            }
        }
        guard let img = ctx.makeImage() else { throw PlatformError("render failed") }
        let data = try ImageEncoding.encode(img, size: (w, h), format: format)
        return EncodedImage(data: data, mediaType: format == .jpeg ? "image/jpeg" : "image/png",
                            space: ImageSpace(imageSize: size, screenRect: area))
    }
}

/// Fixed light-appearance palette: the simulated desktop never follows the host appearance.
private enum Ink {
    static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    static let label = rgb(0x1C1C1E)
    static let secondary = rgb(0x6E6E73)
    static let placeholder = rgb(0x9A9AA0)
    static let accent = rgb(0x0A7AFF)
    static let destructive = rgb(0xFF3B30)
    static let separator = rgb(0x000000, 0.10)
    static let field = rgb(0xFFFFFF)
    static let fieldBorder = rgb(0x000000, 0.16)
    static let control = rgb(0xFFFFFF)
    static let disabledFill = rgb(0xF0F0F3)
    static let disabledText = rgb(0xAEAEB2)
}

private enum Paint {
    // MARK: Desktop

    static func wallpaper(_ r: CGRect, _ ctx: CGContext) {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let sky = CGGradient(colorsSpace: space, colors: [Ink.rgb(0x0B2140), Ink.rgb(0x15506E), Ink.rgb(0x2C8C8F), Ink.rgb(0xA9D8C8)] as CFArray,
                             locations: [0, 0.45, 0.78, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
        // Soft light from the upper right.
        let glow = CGGradient(colorsSpace: space, colors: [Ink.rgb(0xFFFFFF, 0.22), Ink.rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: r.maxX * 0.78, y: r.minY + r.height * 0.18), startRadius: 0,
                               endCenter: CGPoint(x: r.maxX * 0.78, y: r.minY + r.height * 0.18), endRadius: r.width * 0.5, options: [])
        // Layered swells.
        for (i, alpha) in [0.10, 0.08, 0.12].enumerated() {
            let y = r.minY + r.height * (0.58 + CGFloat(i) * 0.12)
            let p = CGMutablePath()
            p.move(to: CGPoint(x: r.minX, y: y))
            p.addCurve(to: CGPoint(x: r.maxX, y: y - 40 + CGFloat(i) * 30),
                       control1: CGPoint(x: r.minX + r.width * 0.3, y: y - 90 + CGFloat(i) * 20),
                       control2: CGPoint(x: r.minX + r.width * 0.65, y: y + 60))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
            ctx.addPath(p); ctx.setFillColor(Ink.rgb(i == 2 ? 0x0B2140 : 0xFFFFFF, alpha)); ctx.fillPath()
        }
    }

    static func menuBar(_ screen: CGRect, app: String, _ ctx: CGContext) {
        let bar = CGRect(x: screen.minX, y: screen.minY, width: screen.width, height: 24)
        ctx.setFillColor(Ink.rgb(0xFFFFFF, 0.62)); ctx.fill(bar)
        ctx.setFillColor(Ink.rgb(0x000000, 0.06)); ctx.fill(CGRect(x: bar.minX, y: bar.maxY - 0.5, width: bar.width, height: 0.5))
        // A neutral system glyph (not a vendor logo).
        ctx.setFillColor(Ink.label)
        ctx.fillEllipse(in: CGRect(x: bar.minX + 16, y: bar.minY + 7, width: 10, height: 10))
        var x = bar.minX + 40
        x += text(app, at: CGPoint(x: x, y: bar.midY), size: 13, weight: .bold, color: Ink.label, ctx: ctx) + 20
        for item in ["File", "Edit", "View", "Window", "Help"] {
            x += text(item, at: CGPoint(x: x, y: bar.midY), size: 13, weight: .regular, color: Ink.label, ctx: ctx) + 18
        }
        let clock = "Tue 9:41"
        let cw = width(clock, size: 13, weight: .medium)
        text(clock, at: CGPoint(x: bar.maxX - 16 - cw, y: bar.midY), size: 13, weight: .medium, color: Ink.label, ctx: ctx)
        // Status items: battery and wifi-like marks.
        let bx = bar.maxX - 16 - cw - 44
        ctx.setStrokeColor(Ink.label); ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: CGRect(x: bx, y: bar.midY - 5, width: 22, height: 10), cornerWidth: 3, cornerHeight: 3, transform: nil))
        ctx.strokePath()
        ctx.setFillColor(Ink.label); ctx.fill(CGRect(x: bx + 2, y: bar.midY - 3, width: 15, height: 6))
        for i in 0..<3 {
            let rr = CGFloat(3 + i * 3)
            ctx.addArc(center: CGPoint(x: bx - 18, y: bar.midY + 4), radius: rr, startAngle: -.pi * 0.75, endAngle: -.pi * 0.25, clockwise: false)
            ctx.strokePath()
        }
    }

    static func window(_ win: WindowSnapshot, focused: Bool, _ ctx: CGContext) {
        let f = win.frame
        let shape = CGPath(roundedRect: f, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: focused ? 22 : 12), blur: focused ? 48 : 24, color: Ink.rgb(0x000000, focused ? 0.38 : 0.22))
        ctx.addPath(shape); ctx.setFillColor(Ink.rgb(0xFFFFFF)); ctx.fillPath()
        ctx.restoreGState()
        // Title bar.
        ctx.saveGState()
        ctx.addPath(shape); ctx.clip()
        let bar = CGRect(x: f.minX, y: f.minY, width: f.width, height: 28)
        ctx.setFillColor(Ink.rgb(focused ? 0xF4F4F6 : 0xF8F8FA)); ctx.fill(bar)
        ctx.setFillColor(Ink.separator); ctx.fill(CGRect(x: f.minX, y: bar.maxY - 0.5, width: f.width, height: 0.5))
        ctx.restoreGState()
        ctx.addPath(shape); ctx.setStrokeColor(Ink.rgb(0x000000, 0.14)); ctx.setLineWidth(0.5); ctx.strokePath()
        let lights: [UInt32] = focused ? [0xFF5F57, 0xFEBC2E, 0x28C840] : [0xDCDCE0, 0xDCDCE0, 0xDCDCE0]
        for (i, c) in lights.enumerated() {
            let dot = CGRect(x: f.minX + 13 + CGFloat(i) * 20, y: f.minY + 8, width: 12, height: 12)
            ctx.setFillColor(Ink.rgb(c)); ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(Ink.rgb(0x000000, 0.12)); ctx.setLineWidth(0.5); ctx.strokeEllipse(in: dot)
        }
        let tw = width(win.title, size: 13, weight: .semibold)
        text(win.title, at: CGPoint(x: f.midX - tw / 2, y: bar.midY), size: 13, weight: .semibold, color: focused ? Ink.label : Ink.secondary, ctx: ctx)
    }

    // MARK: Controls

    static func element(_ e: UIElementSnapshot, _ f: CGRect, _ ctx: CGContext) {
        let name = e.displayName
        switch e.role {
        case "AXButton": button(e, name, f, ctx)
        case "AXPopUpButton", "AXComboBox": popUp(e.value ?? name, f, enabled: e.isEnabled, ctx)
        case "AXTextField", "AXSearchField", "AXTextArea":
            field(e, name, f, search: e.role == "AXSearchField", multiline: e.role == "AXTextArea", ctx)
        case "AXCheckBox": check(e, name, f, ctx)
        case "AXSwitch": toggle(e, name, f, ctx)
        case "AXRadioButton": radio(e, name, f, ctx)
        case "AXRow", "AXMenuItem": row(e, name, f, ctx)
        case "AXTab": tab(e, name, f, ctx)
        case "AXLink":
            text(name, at: CGPoint(x: f.minX, y: f.midY), size: 13, weight: .regular, color: Ink.accent, ctx: ctx)
        case "AXStaticText":
            let v = e.value ?? name
            let lines = v.split(separator: "\n", omittingEmptySubsequences: false).prefix(max(1, Int(f.height / 18)))
            for (i, l) in lines.enumerated() {
                text(String(l), at: CGPoint(x: f.minX, y: f.minY + 9 + CGFloat(i) * 18), size: 13, weight: .regular, color: Ink.label, maxWidth: f.width, ctx: ctx)
            }
        default:
            if !name.isEmpty { text(name, at: CGPoint(x: f.minX, y: f.minY + 8), size: 11.5, weight: .semibold, color: Ink.secondary, maxWidth: f.width, ctx: ctx) }
        }
    }

    static let primaryWords = ["create", "send", "save", "export", "submit", "continue", "sign up", "buy", "done", "ok", "load", "next", "apply", "rate now"]
    static let destructiveWords = ["delete", "remove", "erase", "turn off"]

    static func button(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let n = name.lowercased()
        let destructive = destructiveWords.contains { n.contains($0) }
        let primary = !destructive && primaryWords.contains { n.hasPrefix($0) || n == $0 }
        let r = min(f.height / 2, 9)
        let path = CGPath(roundedRect: f, cornerWidth: r, cornerHeight: r, transform: nil)
        let fg: CGColor
        if !e.isEnabled {
            ctx.addPath(path); ctx.setFillColor(Ink.disabledFill); ctx.fillPath(); fg = Ink.disabledText
        } else if primary || destructive {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: Ink.rgb(0x000000, 0.18))
            ctx.addPath(path); ctx.setFillColor(destructive ? Ink.destructive : Ink.accent); ctx.fillPath()
            ctx.restoreGState()
            fg = Ink.rgb(0xFFFFFF)
        } else {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 1.5, color: Ink.rgb(0x000000, 0.2))
            ctx.addPath(path); ctx.setFillColor(Ink.control); ctx.fillPath()
            ctx.restoreGState()
            ctx.addPath(path); ctx.setStrokeColor(Ink.rgb(0x000000, 0.12)); ctx.setLineWidth(0.5); ctx.strokePath()
            fg = Ink.label
        }
        if e.isFocused { focusRing(path, ctx) }
        let tw = width(name, size: 13, weight: .medium)
        text(name, at: CGPoint(x: f.midX - min(tw, f.width - 12) / 2, y: f.midY), size: 13, weight: primary || destructive ? .semibold : .medium,
             color: fg, maxWidth: f.width - 12, ctx: ctx)
    }

    static func popUp(_ value: String, _ f: CGRect, enabled: Bool, _ ctx: CGContext) {
        let path = CGPath(roundedRect: f, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 1.5, color: Ink.rgb(0x000000, 0.18))
        ctx.addPath(path); ctx.setFillColor(enabled ? Ink.control : Ink.disabledFill); ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(path); ctx.setStrokeColor(Ink.rgb(0x000000, 0.12)); ctx.setLineWidth(0.5); ctx.strokePath()
        text(value, at: CGPoint(x: f.minX + 9, y: f.midY), size: 13, weight: .regular, color: enabled ? Ink.label : Ink.disabledText, maxWidth: f.width - 30, ctx: ctx)
        // Up/down chevrons.
        let cx = f.maxX - 13, cy = f.midY
        ctx.setStrokeColor(Ink.secondary); ctx.setLineWidth(1.4); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.move(to: CGPoint(x: cx - 3, y: cy - 2)); ctx.addLine(to: CGPoint(x: cx, y: cy - 5)); ctx.addLine(to: CGPoint(x: cx + 3, y: cy - 2))
        ctx.move(to: CGPoint(x: cx - 3, y: cy + 2)); ctx.addLine(to: CGPoint(x: cx, y: cy + 5)); ctx.addLine(to: CGPoint(x: cx + 3, y: cy + 2))
        ctx.strokePath()
    }

    static func field(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, search: Bool, multiline: Bool, _ ctx: CGContext) {
        let r: CGFloat = search ? f.height / 2 : 7
        let path = CGPath(roundedRect: f, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.addPath(path); ctx.setFillColor(e.isEnabled ? Ink.field : Ink.disabledFill); ctx.fillPath()
        ctx.addPath(path); ctx.setStrokeColor(e.isFocused ? Ink.accent : Ink.fieldBorder); ctx.setLineWidth(e.isFocused ? 1 : 0.75); ctx.strokePath()
        if e.isFocused { focusRing(path, ctx) }
        var x = f.minX + 9
        if search {
            ctx.setStrokeColor(Ink.secondary); ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: CGRect(x: x, y: f.midY - 5.5, width: 9, height: 9))
            ctx.move(to: CGPoint(x: x + 8, y: f.midY + 2.5)); ctx.addLine(to: CGPoint(x: x + 11.5, y: f.midY + 6)); ctx.strokePath()
            x += 18
        }
        let value = e.isSecure ? String(repeating: "•", count: max(6, e.value?.count ?? 0)) : (e.value ?? "")
        let shown = value.isEmpty ? (e.placeholder ?? name) : value
        let color = value.isEmpty ? Ink.placeholder : Ink.label
        var endX = x
        if multiline {
            let lines = shown.split(separator: "\n", omittingEmptySubsequences: false).prefix(max(1, Int((f.height - 8) / 18)))
            for (i, l) in lines.enumerated() {
                endX = x + text(String(l), at: CGPoint(x: x, y: f.minY + 14 + CGFloat(i) * 18), size: 13, weight: .regular, color: color, maxWidth: f.width - 18, ctx: ctx)
            }
        } else {
            endX = x + text(shown, at: CGPoint(x: x, y: f.midY), size: 13, weight: .regular, color: color, maxWidth: f.maxX - x - 8, ctx: ctx)
        }
        if e.isFocused {
            let caretX = value.isEmpty ? x : min(endX + 1, f.maxX - 6)
            ctx.setFillColor(Ink.accent)
            ctx.fill(CGRect(x: caretX, y: (multiline ? f.minY + 6 : f.midY - 8), width: 1.5, height: 16))
        }
    }

    static func check(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let box = CGRect(x: f.minX + 1, y: f.midY - 7, width: 14, height: 14)
        let path = CGPath(roundedRect: box, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        if e.isSelected {
            ctx.addPath(path); ctx.setFillColor(Ink.accent); ctx.fillPath()
            ctx.setStrokeColor(Ink.rgb(0xFFFFFF)); ctx.setLineWidth(1.8); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: box.minX + 3.2, y: box.midY + 0.3)); ctx.addLine(to: CGPoint(x: box.minX + 6, y: box.maxY - 3.6))
            ctx.addLine(to: CGPoint(x: box.maxX - 3, y: box.minY + 3.6)); ctx.strokePath()
        } else {
            ctx.addPath(path); ctx.setFillColor(Ink.control); ctx.fillPath()
            ctx.addPath(path); ctx.setStrokeColor(Ink.rgb(0x000000, 0.28)); ctx.setLineWidth(0.75); ctx.strokePath()
        }
        text(name, at: CGPoint(x: f.minX + 23, y: f.midY), size: 13, weight: .regular, color: e.isEnabled ? Ink.label : Ink.disabledText, maxWidth: f.width - 24, ctx: ctx)
    }

    static func toggle(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let track = CGRect(x: f.minX + 1, y: f.midY - 10, width: 36, height: 20)
        let path = CGPath(roundedRect: track, cornerWidth: 10, cornerHeight: 10, transform: nil)
        ctx.addPath(path); ctx.setFillColor(e.isSelected ? Ink.accent : Ink.rgb(0xE3E3E8)); ctx.fillPath()
        let knob = CGRect(x: e.isSelected ? track.maxX - 18 : track.minX + 2, y: track.minY + 2, width: 16, height: 16)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2, color: Ink.rgb(0x000000, 0.25))
        ctx.setFillColor(Ink.rgb(0xFFFFFF)); ctx.fillEllipse(in: knob)
        ctx.restoreGState()
        text(name, at: CGPoint(x: f.minX + 46, y: f.midY), size: 13, weight: .regular, color: Ink.label, maxWidth: f.width - 46, ctx: ctx)
    }

    static func radio(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let c = CGRect(x: f.minX + 1, y: f.midY - 7, width: 14, height: 14)
        if e.isSelected {
            ctx.setFillColor(Ink.accent); ctx.fillEllipse(in: c)
            ctx.setFillColor(Ink.rgb(0xFFFFFF)); ctx.fillEllipse(in: c.insetBy(dx: 4.5, dy: 4.5))
        } else {
            ctx.setFillColor(Ink.control); ctx.fillEllipse(in: c)
            ctx.setStrokeColor(Ink.rgb(0x000000, 0.28)); ctx.setLineWidth(0.75); ctx.strokeEllipse(in: c)
        }
        text(name, at: CGPoint(x: f.minX + 23, y: f.midY), size: 13, weight: .regular, color: Ink.label, maxWidth: f.width - 24, ctx: ctx)
    }

    static func row(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let fg: CGColor
        if e.isSelected {
            ctx.addPath(CGPath(roundedRect: f.insetBy(dx: 2, dy: 1), cornerWidth: 6, cornerHeight: 6, transform: nil))
            ctx.setFillColor(Ink.accent); ctx.fillPath()
            fg = Ink.rgb(0xFFFFFF)
        } else { fg = Ink.label }
        var x = f.minX + 10
        if let kind = fileKind(name) {
            icon(kind, CGRect(x: x, y: f.midY - 8, width: 14, height: 16), selected: e.isSelected, ctx)
            x += 22
        }
        text(name, at: CGPoint(x: x, y: f.midY), size: 13, weight: .regular, color: fg, maxWidth: f.maxX - x - 6, ctx: ctx)
    }

    static func tab(_ e: UIElementSnapshot, _ name: String, _ f: CGRect, _ ctx: CGContext) {
        let path = CGPath(roundedRect: f.insetBy(dx: 1, dy: 1), cornerWidth: min(f.height / 2, 8), cornerHeight: min(f.height / 2, 8), transform: nil)
        if e.isSelected {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 2, color: Ink.rgb(0x000000, 0.2))
            ctx.addPath(path); ctx.setFillColor(Ink.control); ctx.fillPath()
            ctx.restoreGState()
        } else {
            ctx.addPath(path); ctx.setFillColor(Ink.rgb(0x000000, 0.05)); ctx.fillPath()
        }
        let tw = width(name, size: 12.5, weight: e.isSelected ? .semibold : .regular)
        text(name, at: CGPoint(x: f.midX - min(tw, f.width - 8) / 2, y: f.midY), size: 12.5, weight: e.isSelected ? .semibold : .regular,
             color: e.isSelected ? Ink.label : Ink.secondary, maxWidth: f.width - 8, ctx: ctx)
    }

    static func focusRing(_ path: CGPath, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.addPath(path); ctx.setStrokeColor(Ink.rgb(0x0A7AFF, 0.35)); ctx.setLineWidth(3.5); ctx.strokePath()
        ctx.restoreGState()
    }

    enum FileKind { case pdf, doc, sheet, folder, image }

    static func fileKind(_ name: String) -> FileKind? {
        let n = name.lowercased()
        if n.hasSuffix(".pdf") { return .pdf }
        if n.hasSuffix(".numbers") || n.hasSuffix(".csv") || n.hasSuffix(".xlsx") { return .sheet }
        if n.hasSuffix(".txt") || n.hasSuffix(".md") || n.hasSuffix(".pages") || n.hasSuffix(".docx") { return .doc }
        if n.hasSuffix(".png") || n.hasSuffix(".jpg") || n.hasSuffix(".heic") { return .image }
        if ["archive", "inbox", "documents", "desktop", "downloads", "projects"].contains(n) { return .folder }
        return nil
    }

    static func icon(_ kind: FileKind, _ r: CGRect, selected: Bool, _ ctx: CGContext) {
        if kind == .folder {
            let body = CGPath(roundedRect: CGRect(x: r.minX - 1, y: r.minY + 4, width: r.width + 2, height: r.height - 5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            ctx.setFillColor(selected ? Ink.rgb(0xFFFFFF, 0.9) : Ink.rgb(0x58B4F5)); ctx.addPath(body); ctx.fillPath()
            ctx.fill(CGRect(x: r.minX - 1, y: r.minY + 2, width: 7, height: 4))
            return
        }
        let page = CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)
        ctx.setFillColor(Ink.rgb(0xFFFFFF)); ctx.addPath(page); ctx.fillPath()
        ctx.setStrokeColor(Ink.rgb(0x000000, 0.25)); ctx.setLineWidth(0.6); ctx.addPath(page); ctx.strokePath()
        let tint: UInt32 = switch kind { case .pdf: 0xE5483B; case .sheet: 0x2DBE60; case .image: 0xB86BEA; default: 0x4C8DF6 }
        ctx.setFillColor(Ink.rgb(tint)); ctx.fill(CGRect(x: r.minX + 2, y: r.maxY - 6, width: r.width - 4, height: 3.5))
    }

    // MARK: Text

    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont { NSFont.systemFont(ofSize: size, weight: weight) }

    static func width(_ s: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: font(size, weight)]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Draws one line vertically centred on `p.y`; truncates with an ellipsis past `maxWidth`. Returns the drawn width.
    @discardableResult
    static func text(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight, color: CGColor, maxWidth: CGFloat = .greatestFiniteMagnitude, ctx: CGContext) -> CGFloat {
        guard !s.isEmpty else { return 0 }
        let f = font(size, weight)
        let attr = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: NSColor(cgColor: color) ?? .black])
        var line = CTLineCreateWithAttributedString(attr)
        var w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if w > maxWidth, maxWidth > 12 {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: f, .foregroundColor: NSColor(cgColor: color) ?? .black]))
            if let t = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsis) { line = t; w = maxWidth }
        }
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: p.x, y: p.y + f.capHeight / 2)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
        return w
    }

}

extension CGSimRenderer {
    static func fixtureLabel(_ text: String, at point: CGPoint, size: CGFloat, dimmed: Bool, context: CGContext) {
        Paint.text(text, at: point, size: size, weight: .medium,
                   color: dimmed ? Ink.rgb(0xADB2BA) : Ink.label, ctx: context)
    }
}

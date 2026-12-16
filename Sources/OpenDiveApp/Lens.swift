import AppKit
import SwiftUI

extension CompanionState {
    var color: Color {
        switch self {
        case .idle, .thinking: Depth.lagoon
        case .listening: Depth.azure
        case .acting: Depth.lagoon
        case .waiting: Depth.coral
        case .paused, .stopped: Depth.amber
        case .done: Depth.mint
        case .error: Depth.rose
        }
    }

    /// Present-tense status line for the panel header.
    var headline: String {
        switch self {
        case .idle: "Ready"
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .acting: "Working"
        case .waiting: "Needs you"
        case .paused: "Paused"
        case .stopped: "Stopped"
        case .done: "Done"
        case .error: "Needs attention"
        }
    }
}

/// The companion: an ink ring and a highlighter core printed over an offset ink plate.
/// One drawing at every size; state changes colour, glyph and motion.
struct Lens: View {
    var state: CompanionState
    /// 0…1 voice level, used while listening.
    var level: Double = 0
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    @State private var shake = false

    var body: some View {
        let animated = !theme.reduceMotion && [.listening, .thinking, .acting, .waiting].contains(state)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            GeometryReader { g in
                let s = min(g.size.width, g.size.height)
                ZStack {
                    if state == .listening && !theme.reduceMotion { sonar(s, time) }
                    if state == .waiting && !theme.reduceMotion {
                        let p = (time.truncatingRemainder(dividingBy: 2)) / 2
                        Circle().stroke(state.color.opacity(0.5 * (1 - p)), lineWidth: s * 0.05).scaleEffect(1 + p * 0.35)
                    }
                    ring(s, time)
                    core(s)
                    glyph(s).frame(width: s * 0.36, height: s * 0.36)
                }
                .frame(width: s, height: s)
                .scaleEffect(state == .acting && !theme.reduceMotion ? 0.94 + 0.03 * sin(time * 5) : 1)
                .offset(x: shake ? s * 0.06 : 0)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(theme.spring(), value: state)
        .onChange(of: state) { _, new in
            guard new == .error, !theme.reduceMotion else { return }
            withAnimation(.spring(response: 0.08, dampingFraction: 0.2).repeatCount(3, autoreverses: true)) { shake = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { withAnimation(.spring) { shake = false } }
        }
        .accessibilityElement()
        .accessibilityLabel("OpenDive, \(state.headline)")
    }

    private func sonar(_ s: CGFloat, _ time: Double) -> some View {
        ZStack {
            ForEach(0..<3, id: \.self) { i in
                let p = ((time / 1.4) + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                Circle()
                    .stroke(Depth.azure.opacity((1 - p) * (0.35 + level * 0.5)), lineWidth: s * 0.04)
                    .scaleEffect(1 + p * (0.35 + level * 0.45))
            }
        }
    }

    private func ring(_ s: CGFloat, _ time: Double) -> some View {
        ZStack {
            Circle().inset(by: s * 0.04).stroke(state.color.opacity(state == .idle ? 0.45 : 0.9), lineWidth: max(1.2, s * 0.055))
            if state == .thinking && !theme.reduceMotion {
                Circle().inset(by: s * 0.04)
                    .trim(from: 0, to: 0.28)
                    .stroke(AngularGradient(colors: [.clear, Depth.ink.opacity(0.9)], center: .center, startAngle: .degrees(0), endAngle: .degrees(100)),
                            style: StrokeStyle(lineWidth: max(1.4, s * 0.07), lineCap: .round))
                    .rotationEffect(.degrees(time * 240))
            }
        }
    }

    private func core(_ s: CGFloat) -> some View {
        // Two flat plates, printed slightly out of register: the second plate peeks out below-right and
        // overprints the first (the top plate prints over it). No glow, no specular highlight.
        // Explicit frames, not `inset(by:)`: offscreen renders mis-place inset circles.
        let plates = (state == .idle || state == .thinking) ? [theme.primary, Depth.plate] : [state.color, state.color]
        let d = s * 0.56, off = s * 0.035
        return ZStack {
            Circle().fill(plates[1]).frame(width: d, height: d).offset(x: off, y: off).opacity(state == .idle || state == .thinking ? 0.9 : 0)
            Circle().fill(plates[0]).frame(width: d, height: d)
        }
        .frame(width: d + off, height: d + off)
        .opacity(state == .idle ? 0.92 : 1)
    }

    @ViewBuilder private func glyph(_ s: CGFloat) -> some View {
        let w = max(1.4, s * 0.075)
        let ink = Depth.onPlate
        switch state {
        case .done: LensGlyph.Check().trim(from: 0, to: 1).stroke(ink, style: StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round))
        case .paused: LensGlyph.Bars().fill(ink)
        case .stopped: RoundedRectangle(cornerRadius: 1.5).fill(ink).padding(s * 0.02)
        case .waiting: LensGlyph.Bang().fill(ink)
        case .error: LensGlyph.Cross().stroke(ink, style: StrokeStyle(lineWidth: w, lineCap: .round))
        default: EmptyView()
        }
    }
}

enum LensGlyph {
    struct Check: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX + r.width * 0.12, y: r.minY + r.height * 0.55))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.42, y: r.minY + r.height * 0.82))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.9, y: r.minY + r.height * 0.22))
            return p
        }
    }
    struct Cross: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            let i = r.insetBy(dx: r.width * 0.2, dy: r.height * 0.2)
            p.move(to: CGPoint(x: i.minX, y: i.minY)); p.addLine(to: CGPoint(x: i.maxX, y: i.maxY))
            p.move(to: CGPoint(x: i.maxX, y: i.minY)); p.addLine(to: CGPoint(x: i.minX, y: i.maxY))
            return p
        }
    }
    struct Bars: Shape {
        func path(in r: CGRect) -> Path {
            let w = r.width * 0.22, h = r.height * 0.7, y = r.midY - h / 2
            return Path { p in
                p.addRoundedRect(in: CGRect(x: r.midX - w * 1.35, y: y, width: w, height: h), cornerSize: CGSize(width: w / 2, height: w / 2))
                p.addRoundedRect(in: CGRect(x: r.midX + w * 0.35, y: y, width: w, height: h), cornerSize: CGSize(width: w / 2, height: w / 2))
            }
        }
    }
    struct Bang: Shape {
        func path(in r: CGRect) -> Path {
            let w = r.width * 0.2
            return Path { p in
                p.addRoundedRect(in: CGRect(x: r.midX - w / 2, y: r.minY + r.height * 0.05, width: w, height: r.height * 0.58),
                                 cornerSize: CGSize(width: w / 2, height: w / 2))
                p.addEllipse(in: CGRect(x: r.midX - w * 0.6, y: r.maxY - w * 1.25, width: w * 1.2, height: w * 1.2))
            }
        }
    }
}

/// Template images for the menu bar, drawn per state so the icon reads at 18 pt in light and dark bars.
enum LensIcon {
    @MainActor private static var cache: [CompanionState: NSImage] = [:]

    @MainActor static func image(_ state: CompanionState) -> NSImage {
        if let i = cache[state] { return i }
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { r in
            NSColor.black.setStroke(); NSColor.black.setFill()
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
            ring.lineWidth = 1.6
            let c = NSPoint(x: r.midX, y: r.midY)
            func line(_ a: NSPoint, _ b: NSPoint, _ w: CGFloat = 1.6) {
                let p = NSBezierPath(); p.move(to: a); p.line(to: b); p.lineWidth = w; p.lineCapStyle = .round; p.stroke()
            }
            switch state {
            case .idle:
                ring.stroke(); NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
            case .thinking:
                let arc = NSBezierPath()
                arc.appendArc(withCenter: c, radius: 7, startAngle: 60, endAngle: 360, clockwise: false)
                arc.lineWidth = 1.6; arc.lineCapStyle = .round; arc.stroke()
                NSBezierPath(ovalIn: NSRect(x: c.x - 2.5, y: c.y - 2.5, width: 5, height: 5)).fill()
            case .listening:
                ring.stroke()
                for (dx, h) in [(-3.0, 2.5), (0.0, 4.5), (3.0, 2.5)] { line(NSPoint(x: c.x + dx, y: c.y - h), NSPoint(x: c.x + dx, y: c.y + h), 1.5) }
            case .acting:
                NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2)).fill()
            case .waiting:
                ring.stroke(); line(NSPoint(x: c.x, y: c.y - 4), NSPoint(x: c.x, y: c.y + 0.8))
                NSBezierPath(ovalIn: NSRect(x: c.x - 1, y: c.y + 2.6, width: 2, height: 2)).fill()
            case .paused:
                ring.stroke(); line(NSPoint(x: c.x - 2, y: c.y - 3), NSPoint(x: c.x - 2, y: c.y + 3)); line(NSPoint(x: c.x + 2, y: c.y - 3), NSPoint(x: c.x + 2, y: c.y + 3))
            case .stopped:
                ring.stroke()
                NSBezierPath(roundedRect: r.insetBy(dx: 4, dy: 4), xRadius: 1, yRadius: 1).fill()
            case .done:
                ring.stroke()
                let p = NSBezierPath(); p.move(to: NSPoint(x: c.x - 3.4, y: c.y + 0.2)); p.line(to: NSPoint(x: c.x - 0.8, y: c.y + 2.8)); p.line(to: NSPoint(x: c.x + 3.6, y: c.y - 2.6))
                p.lineWidth = 1.6; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke()
            case .error:
                ring.stroke(); line(NSPoint(x: c.x - 2.6, y: c.y - 2.6), NSPoint(x: c.x + 2.6, y: c.y + 2.6)); line(NSPoint(x: c.x + 2.6, y: c.y - 2.6), NSPoint(x: c.x - 2.6, y: c.y + 2.6))
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "OpenDive, \(state.headline)"
        cache[state] = img
        return img
    }
}

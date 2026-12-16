import SwiftUI
import OpenDiveCore
import OpenDiveMac

/// What the agent's pointer is doing right now, in words: shown in the pill beside the pointer.
struct CursorIntent: Equatable {
    enum Kind: Equatable { case click, type, open, scroll, drag, key, look, think, wait, done, paused }
    var kind: Kind
    var verb: String
    var object: String?
    var symbol: String
    /// Text that is typed out in the pill while the action runs.
    var typed: String?

    static let thinking = CursorIntent(kind: .think, verb: "Thinking", object: nil, symbol: "sparkles")
    static let looking = CursorIntent(kind: .look, verb: "Reading the screen", object: nil, symbol: "eye")
    static let waiting = CursorIntent(kind: .wait, verb: "Waiting for your OK", object: nil, symbol: "hand.raised.fill")
    static let paused = CursorIntent(kind: .paused, verb: "Paused", object: "you have control", symbol: "pause.fill")
    static let done = CursorIntent(kind: .done, verb: "Done", object: nil, symbol: "checkmark")

    var tint: Color {
        switch kind {
        case .wait: return Depth.coral
        case .done: return Depth.mint
        case .paused: return Depth.amber
        case .think, .look: return Depth.azure
        case .type: return Depth.turmeric
        default: return Depth.lagoon
        }
    }

    /// The intent for a proposed action, from its kind and target.
    static func of(_ p: ActionProposal) -> CursorIntent {
        let name: String? = { if case .element(let e) = p.target, !e.name.isEmpty { return e.name }; return nil }()
        switch p.kind {
        case .press, .click(.left, 1, _): return .init(kind: .click, verb: "Clicking", object: name, symbol: "cursorarrow.click")
        case .click(.right, _, _): return .init(kind: .click, verb: "Right-clicking", object: name, symbol: "contextualmenu.and.cursorarrow")
        case .click(_, let c, _): return .init(kind: .click, verb: c >= 3 ? "Selecting" : "Double-clicking", object: name, symbol: "cursorarrow.click.2")
        case .setValue(let v): return .init(kind: .type, verb: "Typing", object: name.map { "in \($0)" }, symbol: "character.cursor.ibeam", typed: String(v.prefix(48)))
        case .typeText(let t): return .init(kind: .type, verb: "Typing", object: nil, symbol: "keyboard", typed: String(t.prefix(48)))
        case .keyPress(let k, _): return .init(kind: .key, verb: "Pressing", object: HotkeyCenter.Hotkey(key: k.key, modifiers: k.modifiers).description, symbol: "command")
        case .holdKey(let k, _): return .init(kind: .key, verb: "Holding", object: k.key, symbol: "command")
        case .activateApp(let a): return .init(kind: .open, verb: "Opening", object: a, symbol: "macwindow")
        case .scroll(_, let dy, _): return .init(kind: .scroll, verb: dy < 0 ? "Scrolling up" : "Scrolling down", object: name, symbol: dy < 0 ? "arrow.up" : "arrow.down")
        case .drag: return .init(kind: .drag, verb: "Dragging", object: name, symbol: "hand.draw")
        case .focus: return .init(kind: .click, verb: "Going to", object: name, symbol: "scope")
        case .wait: return .init(kind: .look, verb: "Waiting for the app", object: nil, symbol: "hourglass")
        case .observe, .zoom: return .looking
        case .annotate(let a): return .init(kind: .look, verb: "Pointing out", object: a.text ?? name, symbol: "pencil.tip")
        case .clearAnnotations, .moveMouse, .mouseDown, .mouseUp: return .init(kind: .click, verb: "Moving", object: name, symbol: "cursorarrow.motionlines")
        }
    }
}

/// The agent's pointer: travels on a gentle arc, tilts into the move, presses on click, and
/// carries a pill that says what it is doing ("Clicking Send", "Typing dana@…").
struct AgentCursor: View {
    var style: CursorStyle
    var point: CGPoint
    var glideMs: Double
    var intent: CursorIntent?
    var pulse: Int
    @Environment(\.theme) private var theme
    @State private var from: CGPoint?
    @State private var to: CGPoint = .zero
    @State private var progress: CGFloat = 1
    @State private var bend: CGFloat = 1
    @State private var pressed = false

    var body: some View {
        CursorFlight(from: from ?? point, to: from == nil ? point : to, progress: progress, bend: bend,
                     style: style, intent: intent, pressed: pressed, trail: style == .comet && !theme.reduceMotion)
            .onAppear { to = point; from = point }
            .onChange(of: point) { old, new in
                // Start the next flight from wherever the pointer is drawn now.
                let current = CursorFlight.position(from: from ?? old, to: to, progress: progress, bend: bend)
                from = current
                to = new
                bend = (Int(new.x + new.y) % 2 == 0) ? 1 : -1
                progress = 0
                let d = max(0.12, glideMs / 1000)
                withAnimation(theme.reduceMotion ? .linear(duration: 0.01) : .timingCurve(0.45, 0.05, 0.15, 1, duration: d)) { progress = 1 }
            }
            .onChange(of: pulse) { _, _ in
                withAnimation(.easeOut(duration: 0.08)) { pressed = true }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.55).delay(0.09)) { pressed = false }
            }
    }
}

/// One frame of a flight between two points; SwiftUI animates `progress`.
struct CursorFlight: View, @preconcurrency Animatable {
    var from: CGPoint
    var to: CGPoint
    var progress: CGFloat
    var bend: CGFloat
    var style: CursorStyle
    var intent: CursorIntent?
    var pressed: Bool
    var trail: Bool
    @Environment(\.theme) private var theme

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// A quadratic arc whose bow grows with distance (capped), so long moves curve and short ones don't.
    static func position(from a: CGPoint, to b: CGPoint, progress t: CGFloat, bend: CGFloat) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = max(1, hypot(dx, dy))
        let bow = min(len * 0.16, 90) * bend
        let c = CGPoint(x: (a.x + b.x) / 2 - dy / len * bow, y: (a.y + b.y) / 2 + dx / len * bow)
        let u = 1 - t
        return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
    }

    var body: some View {
        let p = Self.position(from: from, to: to, progress: progress, bend: bend)
        let ahead = Self.position(from: from, to: to, progress: min(1, progress + 0.04), bend: bend)
        let moving = progress < 0.98 && hypot(to.x - from.x, to.y - from.y) > 4
        // Lean into horizontal travel, up to 10°, straightening on arrival.
        let tilt = moving ? max(-10, min(10, (ahead.x - p.x) * 0.9)) : 0
        ZStack(alignment: .topLeading) {
            Color.clear
            if trail && moving {
                ForEach(1..<6) { i in
                    let q = Self.position(from: from, to: to, progress: max(0, progress - CGFloat(i) * 0.035), bend: bend)
                    Circle().fill(theme.primary.opacity(0.32 - Double(i) * 0.05))
                        .frame(width: CGFloat(9 - i), height: CGFloat(9 - i))
                        .position(x: q.x + 2, y: q.y + 3)
                }
            }
            ZStack(alignment: .topLeading) {
                if style != .orb {
                    AgentPointerShape()
                        .fill(Color.white)
                        .overlay(AgentPointerShape().stroke(theme.primary, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round)))
                        .frame(width: 18, height: 24)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .rotationEffect(.degrees(Double(tilt)), anchor: .topLeading)
                        .scaleEffect(pressed ? 0.8 : 1, anchor: .topLeading)
                } else {
                    Circle().fill(theme.gradient).frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2))
                        .scaleEffect(pressed ? 0.75 : 1)
                        .offset(x: -7, y: -7)
                }
                if let intent { IntentPill(intent: intent).offset(x: style == .orb ? 12 : 17, y: style == .orb ? 8 : 21) }
            }
            .fixedSize()
            .offset(x: p.x, y: p.y)
        }
    }
}

/// "Clicking Send", with the step's symbol and a tint for its kind. Typing reveals its text.
struct IntentPill: View {
    var intent: CursorIntent
    @Environment(\.theme) private var theme
    @State private var shownAt = Date()

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(intent.tint).frame(width: 18, height: 18)
                Image(systemName: intent.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Depth.onPlate)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(intent.verb).font(.system(size: 12, weight: .heavy)).foregroundStyle(Depth.text)
            if let typed = intent.typed {
                TypedText(text: typed, startedAt: shownAt, reduceMotion: theme.reduceMotion)
            }
            if let o = intent.object {
                Text(o).font(.system(size: 12)).foregroundStyle(Depth.text2).lineLimit(1).truncationMode(.middle)
            }
            if intent.kind == .think || intent.kind == .look { ThinkingDots(color: intent.tint) }
        }
        .frame(maxWidth: 320, alignment: .leading)
        .padding(.leading, 4).padding(.trailing, 11).frame(height: 28)
        .background(Capsule().fill(Depth.raised))
        .overlay(Capsule().strokeBorder(Depth.rule, lineWidth: 1.25))
        .background(Capsule().fill(intent.tint).offset(x: 2.5, y: 2.5))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .fixedSize()
        .animation(theme.spring(0.32), value: intent)
        .onChange(of: intent) { _, _ in shownAt = Date() }
    }
}

/// Reveals text a few characters at a time, like the keystrokes being sent.
struct TypedText: View {
    var text: String
    var startedAt: Date
    var reduceMotion: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { t in
            let n = reduceMotion ? text.count : min(text.count, Int(t.date.timeIntervalSince(startedAt) / 0.028))
            HStack(spacing: 1) {
                Text(String(text.prefix(n))).font(.system(size: 12, design: .monospaced)).foregroundStyle(Depth.text).lineLimit(1)
                if n < text.count { Rectangle().fill(Depth.lagoon).frame(width: 1.5, height: 13) }
            }
        }
    }
}

struct ThinkingDots: View {
    var color: Color
    @Environment(\.theme) private var theme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: theme.reduceMotion)) { t in
            let s = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<3) { i in
                    Circle().fill(color).frame(width: 4, height: 4)
                        .opacity(0.35 + 0.65 * max(0, sin(s * 5 - Double(i) * 0.7)))
                }
            }
        }
    }
}

/// A classic arrow pointer outline, tip at the top-left corner of its frame.
struct AgentPointerShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + h * 0.78))
        p.addLine(to: CGPoint(x: r.minX + w * 0.27, y: r.minY + h * 0.60))
        p.addLine(to: CGPoint(x: r.minX + w * 0.45, y: r.minY + h * 0.98))
        p.addLine(to: CGPoint(x: r.minX + w * 0.62, y: r.minY + h * 0.90))
        p.addLine(to: CGPoint(x: r.minX + w * 0.45, y: r.minY + h * 0.54))
        p.addLine(to: CGPoint(x: r.minX + w * 0.82, y: r.minY + h * 0.54))
        p.closeSubpath()
        return p
    }
}

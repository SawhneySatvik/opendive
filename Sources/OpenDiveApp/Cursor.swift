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

/// Two outlines keep a precise tip legible over both light and dark windows.
struct AgentCursor: View {
    var style: CursorStyle
    var point: CGPoint
    var glideMs: Double
    var intent: CursorIntent?
    var pulse: Int
    var target: CGRect? = nil
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: CGPoint?
    @State private var previous: CGPoint?
    @State private var pressed = false
    @State private var labelSize: CGSize = .zero

    private var still: Bool { reduceMotion || theme.reduceMotion }

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let p = still ? point : position ?? point
            ZStack(alignment: .topLeading) {
                if style == .comet, !still, let previous, previous != p {
                    Path { path in
                        path.move(to: previous)
                        path.addLine(to: p)
                    }.stroke(theme.primary.opacity(0.5), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
                if style == .orb {
                    Circle().stroke(.black, lineWidth: 5)
                        .overlay(Circle().stroke(Depth.highlighter, lineWidth: 2.5))
                        .frame(width: 17, height: 17).position(p)
                } else {
                    AgentPointerShape().fill(Depth.highlighter)
                        .overlay(AgentPointerShape().stroke(.black, style: StrokeStyle(lineWidth: 2.4, lineJoin: .round)))
                        .background(AgentPointerShape().stroke(.white, style: StrokeStyle(lineWidth: 5, lineJoin: .round)))
                        .overlay(Circle().fill(Color.black).frame(width: 6, height: 6).offset(x: -1, y: 1))
                        .frame(width: 21, height: 25)
                        .shadow(color: .black.opacity(0.38), radius: 2, y: 2)
                        .scaleEffect(x: (p.x > bounds.maxX - 27 ? -1 : 1) * (pressed ? 0.82 : 1),
                                     y: (p.y > bounds.maxY - 31 ? -1 : 1) * (pressed ? 0.82 : 1), anchor: .topLeading)
                        .offset(x: p.x, y: p.y)
                }
                if let intent {
                    let box = CursorLayout.label(at: p, size: labelSize, target: target, bounds: bounds)
                    IntentPill(intent: intent)
                        .onGeometryChange(for: CGSize.self, of: { $0.size }) { labelSize = $0 }
                        .offset(x: box?.minX ?? 0, y: box?.minY ?? 0)
                        .opacity(box == nil ? 0 : 1)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .transaction { $0.animation = nil }
            .task(id: point) {
                defer { previous = nil }
                guard !still, glideMs > 0, let from = position, bounds.contains(from), bounds.contains(point) else {
                    position = point
                    return
                }
                let begin = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    let u = min(1, (ProcessInfo.processInfo.systemUptime - begin) * 1000 / glideMs)
                    previous = position
                    position = CursorLayout.position(from: from, to: point, fraction: u * u * (3 - 2*u), bounds: bounds)
                    if u >= 1 { break }
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
            .onChange(of: pulse) { _, _ in
                guard !still else { return }
                pressed = true
                Task {
                    try? await Task.sleep(for: .milliseconds(95))
                    pressed = false
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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
        .lineLimit(1).frame(maxWidth: 288, alignment: .leading)
        .padding(.leading, 4).padding(.trailing, 11).frame(height: 28)
        .background(Capsule().fill(Depth.raised))
        .overlay(Capsule().strokeBorder(Depth.rule, lineWidth: 1.25))
        .background(Capsule().fill(intent.tint).offset(x: 2.5, y: 2.5))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
        .fixedSize(horizontal: true, vertical: true)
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
            let n = reduceMotion ? text.count : max(0, min(text.count, Int(t.date.timeIntervalSince(startedAt) / 0.028)))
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

/// A folded nib with the Lens at its centre. The first vertex is the hot spot.
struct AgentPointerShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: w * 0.16, y: h * 0.95))
        p.addQuadCurve(to: CGPoint(x: w * 0.31, y: h * 0.98), control: CGPoint(x: w * 0.19, y: h * 1.08))
        p.addLine(to: CGPoint(x: w * 0.57, y: h * 0.73))
        p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.68))
        p.addQuadCurve(to: CGPoint(x: w * 0.98, y: h * 0.55), control: CGPoint(x: w * 1.08, y: h * 0.65))
        p.closeSubpath()
        return p
    }
}

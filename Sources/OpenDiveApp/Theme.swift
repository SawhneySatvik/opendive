import SwiftUI
import OpenDiveCore

/// "Depth" design language, printed: Inkbench's ledger paper (light) and stage (dark) surfaces with the
/// highlighter and ink printed as two plates for the brand. Colour is flat spot ink, never a
/// glow; panels sit on a misregistered second plate. Surfaces are our own fills (no backdrop sampling) so
/// offscreen renders, films and the website match the live app.
struct Theme {
    var accent: AccentTheme
    var speed: Double
    var reduceMotion: Bool

    var gradientColors: [Color] {
        switch accent {
        case .aurora: return [Depth.highlighter, Depth.ink]
        case .ocean: return [Depth.azure, Depth.ink]
        case .ember: return [Depth.ember, Depth.ink]
        case .mono: return [Depth.ink, Depth.highlighter]
        }
    }
    /// The first plate: primary buttons, the Lens core, highlights.
    var primary: Color { gradientColors[0] }
    /// The second plate: the offset print under panels and pressed buttons.
    var secondary: Color { gradientColors[1] }
    /// Text and glyphs printed on the first plate.
    var onPrimary: Color {
        switch accent {
        case .aurora: Color(light: 0x1B1611, dark: 0x1B1611)
        case .mono: Depth.onPlate
        case .ocean, .ember: Color(light: 0xFBF5E6, dark: 0x17130F)
        }
    }
    /// Spot colour: riso prints flat, so the "gradient" is the first plate alone.
    var gradient: LinearGradient { LinearGradient(colors: [primary, primary], startPoint: .top, endPoint: .bottom) }
    var angular: AngularGradient { AngularGradient(colors: gradientColors + [gradientColors[0]], center: .center) }

    func spring(_ response: Double = 0.35, damping: Double = 0.86) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: response * speed, dampingFraction: damping)
    }
    func ease(_ d: Double) -> Animation { reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: d * speed) }

    static let danger = Depth.coral
    static let warning = Depth.amber
    static let success = Depth.mint
}

extension AccentTheme {
    var displayName: String {
        switch self {
        case .aurora: "Highlighter"
        case .ocean: "Rule blue"
        case .ember: "Ember"
        case .mono: "Ink"
        }
    }
}

/// Design tokens. Every colour adapts: light is Inkbench's ledger paper, dark is its stage.
enum Depth {
    static let canvas = Color(light: 0xEADFC6, dark: 0x120E0B)
    static let surface = Color(light: 0xF3EAD7, dark: 0x1B1611)
    static let raised = Color(light: 0xFBF5E6, dark: 0x241C14)
    static let sunken = Color(light: 0xE6DABF, dark: 0x0F0C09)
    static let hairline = Color(lightRGBA: (0x1B1611, 0.15), darkRGBA: (0xF3EAD7, 0.11))
    /// The printed rule round panels and fields: ink on paper, a faint cream line on stage.
    static let rule = Color(lightRGBA: (0x1B1611, 0.82), darkRGBA: (0xF3EAD7, 0.2))
    static let ink = Color(light: 0x1B1611, dark: 0xF3EAD7)
    /// Text on a filled plate.
    static let onPlate = Color(light: 0xFBF5E6, dark: 0x17130F)
    static let text = Color(light: 0x1B1611, dark: 0xF3EAD7)
    static let text2 = Color(light: 0x6E5F4C, dark: 0xA8977D)
    static let text3 = Color(light: 0x71604D, dark: 0xAD9E88)

    /// Inkbench's highlighter: the brand plate. `turmeric` is its readable ink on paper.
    static let highlighter = Color(light: 0xF0B429, dark: 0xF0B429)
    static let turmeric = Color(light: 0x8A5A00, dark: 0xF0B429)
    static let ember = Color(light: 0xD9452F, dark: 0xFF7A5C)
    /// Historical token names kept for compatibility: `lagoon` is now the ink stroke of the Lens and
    /// focus rings, `azure` the ledger's rule blue, `coral` the margin red, `amber` turmeric ink.
    static let lagoon = ink
    static let azure = Color(light: 0x3D6A9A, dark: 0xA9BCCB)
    static let coral = Color(light: 0xB4232A, dark: 0xF06A52)
    static let amber = turmeric
    static let mint = Color(light: 0x16652F, dark: 0x7FD196)
    static let rose = Color(light: 0xA33022, dark: 0xFF826A)
    /// The plate printed under panels: ink on paper, a dim highlighter on stage.
    static let plate = Color(lightRGBA: (0x1B1611, 0.92), darkRGBA: (0xF0B429, 0.55))

    static let brand = LinearGradient(colors: [highlighter, highlighter], startPoint: .top, endPoint: .bottom)

    enum Radius {
        static let panel: CGFloat = 14
        static let card: CGFloat = 8
        static let field: CGFloat = 7
        static let control: CGFloat = 6
    }
}

extension Font {
    /// Heavy expanded display face for titles and verdicts, the app's stand-in for a poster grotesque.
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .black).width(.expanded) }
    /// Monospaced label face; pair with `.label()` for the uppercase tracked style.
    static func label(_ size: CGFloat = 10) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }
    /// Monospaced data: costs, timings, model ids, sizes.
    static func data(_ size: CGFloat = 11.5) -> Font { .system(size: size, weight: .medium, design: .monospaced) }
}

extension View {
    /// Uppercase tracked mono label, Inkbench's section-label style.
    func label(_ size: CGFloat = 10, color: Color = Depth.text2) -> some View {
        font(.label(size)).tracking(size * 0.12).textCase(.uppercase).foregroundStyle(color)
    }
}

/// Riso halftone dots. `fade` grows the dots towards the top trailing corner, the printed gradient.
struct Halftone: View {
    var spacing: CGFloat = 7
    var radius: CGFloat = 0.8
    var color: Color = Depth.ink
    var fade = false
    var body: some View {
        Canvas { ctx, size in
            var path = Path()
            let maxD = max(1, hypot(size.width, size.height) * 0.62)
            var y: CGFloat = 0, row = 0
            while y < size.height + spacing {
                var x: CGFloat = row.isMultiple(of: 2) ? 0 : spacing / 2
                while x < size.width + spacing {
                    var r = radius
                    if fade { r = radius * max(0, 1 - hypot(size.width - x, y) / maxD) }
                    if r > 0.15 { path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
                    x += spacing
                }
                y += spacing * 0.866; row += 1
            }
            ctx.fill(path, with: .color(color))
        }
        .allowsHitTesting(false)
    }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(lightRGBA: (light, 1), darkRGBA: (dark, 1))
    }

    init(lightRGBA: (UInt32, Double), darkRGBA: (UInt32, Double)) {
        func ns(_ hex: UInt32, _ a: Double) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: a)
        }
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(darkRGBA.0, darkRGBA.1) : ns(lightRGBA.0, lightRGBA.1)
        })
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme(accent: .aurora, speed: 1, reduceMotion: false)
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

/// Panel surface: paper with its tooth, a halftone corner in the second plate, a printed rule and the
/// second plate showing a few points down and right, as if the sheet went through slightly out of register.
struct GlassBackground: View {
    var cornerRadius: CGFloat = Depth.Radius.panel
    var shadow = true
    var plate = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.theme) private var theme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        ZStack {
            shape.fill(Depth.surface)
            Halftone(spacing: 10, radius: 2.6, color: Depth.highlighter, fade: true).opacity(dark ? 0.16 : 0.42).clipShape(shape)
            Halftone(spacing: 5, radius: 0.5, color: Depth.ink).opacity(dark ? 0.06 : 0.07).clipShape(shape)
        }
        .overlay(shape.strokeBorder(Depth.rule, lineWidth: 1.25))
        .background(shape.fill(plate ? Depth.plate : .clear).offset(x: 4, y: 4))
        .shadow(color: .black.opacity(shadow ? (dark ? 0.45 : 0.16) : 0), radius: 24, y: 14)
    }
}

/// Card inside a panel: a lighter sheet with a hairline. A tint adds a ledger margin rule down the left.
struct DepthCard<Content: View>: View {
    var tint: Color?
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous)
        content
            .padding(padding)
            .padding(.leading, tint == nil ? 0 : 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Depth.raised))
            .background(shape.fill(tint?.opacity(0.07) ?? .clear))
            .overlay(alignment: .leading) { if let tint { Rectangle().fill(tint).frame(width: 3.5) } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(tint?.opacity(0.5) ?? Depth.hairline, lineWidth: 1))
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blending: NSVisualEffectView.BlendingMode
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

/// Small printed label for modes, routes and metrics: monospaced, square-cornered.
struct Chip: View {
    var icon: String?
    var text: String
    var tint: Color = Depth.text2
    var filled = false
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .bold)) }
            Text(text).font(.data(10.5)).lineLimit(1)
        }
        .padding(.horizontal, 7).padding(.vertical, 3)
        .foregroundStyle(filled ? Depth.onPlate : tint)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(filled ? tint : tint.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(tint.opacity(filled ? 0 : 0.28), lineWidth: 1))
    }
}

/// Keyboard shortcut drawn as a printed keycap with a heavier bottom edge.
struct KeyHint: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.data(10))
            .foregroundStyle(Depth.text2)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Depth.raised))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Depth.rule.opacity(0.5)))
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Depth.rule.opacity(0.5)).offset(y: 1.5))
    }
}

/// Buttons, printed. Primary is the first plate with the second showing below-right; pressing pulls the
/// sheet into register (the plate slides under and the label moves 1.5 pt).
struct DepthButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger, quiet }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Depth.Radius.control, style: .continuous)
        let pressed = configuration.isPressed
        let lift: CGFloat = (kind == .primary || kind == .danger) && !pressed ? 2 : 0
        return configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .bold))
            .lineLimit(1)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(height: compact ? 26 : 30)
            .foregroundStyle(foreground)
            .background {
                switch kind {
                case .primary: shape.fill(theme.primary)
                case .danger: shape.fill(Depth.coral)
                case .secondary: shape.fill(pressed ? Depth.sunken : Depth.raised).overlay(shape.strokeBorder(Depth.rule.opacity(0.55), lineWidth: 1))
                case .quiet: shape.fill(Color.primary.opacity(pressed ? 0.08 : 0.001))
                }
            }
            .offset(x: pressed && kind != .quiet ? 1.5 : 0, y: pressed && kind != .quiet ? 1.5 : 0)
            .background {
                switch kind {
                case .primary: shape.fill(Depth.plate).offset(x: lift, y: lift)
                case .danger: shape.fill(Depth.ink).offset(x: lift, y: lift)
                default: EmptyView()
                }
            }
            .opacity(enabled ? 1 : 0.45)
            .animation(theme.reduceMotion ? nil : .spring(response: 0.18, dampingFraction: 0.7), value: pressed)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .primary: theme.onPrimary
        case .danger: Depth.onPlate
        case .secondary, .quiet: Depth.text
        }
    }
}

extension ButtonStyle where Self == DepthButtonStyle {
    static func depth(_ kind: DepthButtonStyle.Kind = .secondary, compact: Bool = false) -> DepthButtonStyle {
        DepthButtonStyle(kind: kind, compact: compact)
    }
}

/// Animated shimmer for "thinking" text.
struct Shimmer: ViewModifier {
    @State private var phase: CGFloat = -1
    var active: Bool
    func body(content: Content) -> some View {
        content.overlay {
            if active {
                GeometryReader { g in
                    LinearGradient(colors: [.clear, Color.white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: g.size.width * 0.6)
                        .offset(x: phase * g.size.width * 1.6)
                        .blendMode(.plusLighter)
                }
                .mask(content)
                .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 } }
            }
        }
    }
}

extension View {
    func shimmer(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
}

extension InteractionMode {
    var title: String {
        switch self {
        case .assist: return "Assist"
        case .copilot: return "Copilot"
        case .autonomous: return "Autonomous"
        case .research: return "Research"
        }
    }
    var shortTitle: String { self == .autonomous ? "Auto" : title }
    var icon: String {
        switch self {
        case .assist: return "hand.point.up.left"
        case .copilot: return "person.2"
        case .autonomous: return "bolt"
        case .research: return "flask"
        }
    }
    var explanation: String {
        switch self {
        case .assist: return "Points to what to click. Never touches the mouse or keyboard."
        case .copilot: return "Acts while you watch. Your input pauses it; risky actions ask first."
        case .autonomous: return "Finishes the task in the apps you allowed. Risky actions still ask."
        case .research: return "Copilot plus full telemetry: routing, latencies and the inspector."
        }
    }
}

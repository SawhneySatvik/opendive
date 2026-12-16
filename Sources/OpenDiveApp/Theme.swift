import SwiftUI
import OpenDiveCore

/// "Depth" design language. Neutral layered surfaces, one brand gradient,
/// colour reserved for state. Surfaces are drawn with our own fills (no backdrop sampling) so
/// offscreen renders, films and the website match the live app.
struct Theme {
    var accent: AccentTheme
    var speed: Double
    var reduceMotion: Bool

    var gradientColors: [Color] {
        switch accent {
        case .aurora: return [Depth.lagoon, Depth.azure]
        case .ocean: return [Depth.azure, Color(light: 0x4F5BD5, dark: 0x7C86FF)]
        case .ember: return [Depth.coral, Depth.amber]
        case .mono: return [Color(light: 0x2A3442, dark: 0xD9E1EA), Color(light: 0x5D6B7D, dark: 0x8D9AAB)]
        }
    }
    var primary: Color { gradientColors[0] }
    var secondary: Color { gradientColors[1] }
    var gradient: LinearGradient { LinearGradient(colors: gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing) }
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
        case .aurora: "Lagoon"
        case .ocean: "Azure"
        case .ember: "Coral"
        case .mono: "Graphite"
        }
    }
}

/// Design tokens. Every colour adapts to light and dark appearance.
enum Depth {
    static let canvas = Color(light: 0xEEF2F6, dark: 0x070B12)
    static let surface = Color(light: 0xFFFFFF, dark: 0x0F1621)
    static let raised = Color(light: 0xF3F6F9, dark: 0x172131)
    static let sunken = Color(light: 0xE8EDF2, dark: 0x0A111B)
    static let hairline = Color(lightRGBA: (0x0C1420, 0.09), darkRGBA: (0xFFFFFF, 0.08))
    static let text = Color(light: 0x0C1420, dark: 0xEAF0F6)
    static let text2 = Color(light: 0x566375, dark: 0x97A6B8)
    static let text3 = Color(light: 0x8794A6, dark: 0x627186)

    static let lagoon = Color(light: 0x0B9C8F, dark: 0x2BD9C8)
    static let azure = Color(light: 0x1F7AE0, dark: 0x4AA8FF)
    static let coral = Color(light: 0xE5543A, dark: 0xFF7A5C)
    static let amber = Color(light: 0xC98500, dark: 0xFFC15A)
    static let mint = Color(light: 0x14A66A, dark: 0x45E0A0)
    static let rose = Color(light: 0xD7354F, dark: 0xFF5D7A)

    static let brand = LinearGradient(colors: [lagoon, azure], startPoint: .topLeading, endPoint: .bottomTrailing)

    enum Radius {
        static let panel: CGFloat = 20
        static let card: CGFloat = 14
        static let field: CGFloat = 12
        static let control: CGFloat = 9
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

/// Panel surface: near-opaque fill, top highlight, hairline and a soft two-layer shadow.
struct GlassBackground: View {
    var cornerRadius: CGFloat = Depth.Radius.panel
    var shadow = true
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            VisualEffect(material: .hudWindow, blending: .behindWindow).clipShape(shape)
            shape.fill(Depth.surface.opacity(0.95))
            shape.fill(LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.05 : 0.5), .clear],
                                      startPoint: .top, endPoint: .center))
        }
        .overlay(shape.strokeBorder(Depth.hairline, lineWidth: 1))
        .overlay(shape.inset(by: 1).stroke(LinearGradient(colors: [Color.white.opacity(scheme == .dark ? 0.08 : 0.7), .clear],
                                                          startPoint: .top, endPoint: .init(x: 0.5, y: 0.18)), lineWidth: 1))
        .shadow(color: .black.opacity(shadow ? (scheme == .dark ? 0.4 : 0.14) : 0), radius: 32, y: 18)
        .shadow(color: .black.opacity(shadow ? (scheme == .dark ? 0.25 : 0.08) : 0), radius: 3, y: 1)
    }
}

/// Card inside a panel.
struct DepthCard<Content: View>: View {
    var tint: Color?
    var padding: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Depth.raised))
            .background(shape.fill(tint?.opacity(0.10) ?? .clear))
            .overlay(shape.strokeBorder(tint?.opacity(0.35) ?? Depth.hairline, lineWidth: 1))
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

/// Small rounded label for modes, routes and metrics.
struct Chip: View {
    var icon: String?
    var text: String
    var tint: Color = Depth.text2
    var filled = false
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .medium)).lineLimit(1).monospacedDigit()
        }
        .padding(.horizontal, 8).padding(.vertical, 3.5)
        .foregroundStyle(filled ? Color.white : tint)
        .background(Capsule().fill(filled ? tint : tint.opacity(0.12)))
    }
}

/// Keyboard shortcut drawn as keycaps.
struct KeyHint: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(Depth.text3)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Depth.sunken))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Depth.hairline))
    }
}

/// Primary, secondary and destructive buttons in the Depth style.
struct DepthButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger, quiet }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Depth.Radius.control, style: .continuous)
        return configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(height: compact ? 26 : 30)
            .foregroundStyle(foreground)
            .background {
                switch kind {
                case .primary: shape.fill(theme.gradient)
                case .danger: shape.fill(Depth.coral)
                case .secondary: shape.fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.07)).overlay(shape.strokeBorder(Depth.hairline))
                case .quiet: shape.fill(Color.primary.opacity(configuration.isPressed ? 0.08 : 0.001))
                }
            }
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
            .scaleEffect(configuration.isPressed && !theme.reduceMotion ? 0.98 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(shape)
    }

    private var foreground: Color {
        switch kind {
        case .primary: Color(light: 0xFFFFFF, dark: 0x04151A)
        case .danger: .white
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

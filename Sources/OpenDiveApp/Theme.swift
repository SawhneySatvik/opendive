import SwiftUI
import OpenDiveCore

/// Visual language: soft glass surfaces, one vivid gradient accent per theme, calm motion.
struct Theme {
    var accent: AccentTheme
    var speed: Double
    var reduceMotion: Bool

    var gradientColors: [Color] {
        switch accent {
        case .aurora: return [Color(red: 0.36, green: 0.42, blue: 1.0), Color(red: 0.66, green: 0.35, blue: 0.98), Color(red: 0.16, green: 0.83, blue: 0.86)]
        case .ocean: return [Color(red: 0.0, green: 0.55, blue: 1.0), Color(red: 0.0, green: 0.78, blue: 0.85), Color(red: 0.35, green: 0.45, blue: 1.0)]
        case .ember: return [Color(red: 1.0, green: 0.45, blue: 0.25), Color(red: 1.0, green: 0.28, blue: 0.5), Color(red: 1.0, green: 0.72, blue: 0.2)]
        case .mono: return [Color(white: 0.92), Color(white: 0.62), Color(white: 0.8)]
        }
    }
    var primary: Color { gradientColors[0] }
    var secondary: Color { gradientColors[1] }
    var gradient: LinearGradient { LinearGradient(colors: gradientColors, startPoint: .topLeading, endPoint: .bottomTrailing) }
    var angular: AngularGradient { AngularGradient(colors: gradientColors + [gradientColors[0]], center: .center) }

    func spring(_ response: Double = 0.38, damping: Double = 0.82) -> Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .spring(response: response * speed, dampingFraction: damping)
    }
    func ease(_ d: Double) -> Animation { reduceMotion ? .linear(duration: 0.01) : .easeInOut(duration: d * speed) }

    static let danger = Color(red: 1.0, green: 0.33, blue: 0.36)
    static let warning = Color(red: 1.0, green: 0.72, blue: 0.22)
    static let success = Color(red: 0.25, green: 0.84, blue: 0.5)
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

/// Frosted panel background with a hairline highlight.
struct GlassBackground: View {
    var cornerRadius: CGFloat = 22
    var body: some View {
        ZStack {
            VisualEffect(material: .hudWindow, blending: .behindWindow)
            LinearGradient(colors: [Color.white.opacity(0.06), Color.clear], startPoint: .top, endPoint: .bottom)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.05)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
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

/// Small rounded label used for modes, routes and metrics.
struct Chip: View {
    var icon: String?
    var text: String
    var tint: Color = .secondary
    var filled = false
    var body: some View {
        HStack(spacing: 4) {
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(.system(size: 11, weight: .medium, design: .rounded)).lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .foregroundStyle(filled ? Color.white : tint)
        .background(Capsule().fill(filled ? tint.opacity(0.9) : tint.opacity(0.14)))
    }
}

/// Animated shimmer for "thinking" states.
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
        case .assist: return "Shows you where to click with on-screen annotations. Never touches the mouse or keyboard."
        case .copilot: return "Acts with you watching. Your input pauses it; consequential actions ask first."
        case .autonomous: return "Completes the task on its own within the apps you allowed. Consequential actions still ask."
        case .research: return "Copilot plus full telemetry: routing scores, latencies and the inspector."
        }
    }
}

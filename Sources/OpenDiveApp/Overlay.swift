import AppKit
import SwiftUI
import OpenDiveCore

/// Maps global screen points (top-left origin) into a view's coordinate space.
struct OverlayGeometry {
    var origin: CGPoint
    var scale: CGFloat
    func point(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) * scale, y: (p.y - origin.y) * scale) }
    func rect(_ r: CGRect) -> CGRect {
        let o = point(r.origin)
        return CGRect(x: o.x, y: o.y, width: r.width * scale, height: r.height * scale)
    }
}

/// Agent cursor, target highlight, click ripples, annotations and the in-control glow.
struct OverlayView: View {
    @Environment(AppModel.self) private var model
    var geometry: OverlayGeometry
    var showEdgeGlow: Bool
    @State private var ripples: [Ripple] = []

    struct Ripple: Identifiable { let id = UUID(); let point: CGPoint }

    var body: some View {
        let theme = model.theme
        ZStack(alignment: .topLeading) {
            if showEdgeGlow && model.agentActive && model.settings.appearance.screenGlow {
                EdgeGlow().transition(.opacity)
            }
            ForEach(Array(model.annotations.enumerated()), id: \.offset) { i, a in
                AnnotationShape(annotation: a, index: i + 1, rect: geometry.rect(a.rect))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
            if let h = model.highlight, model.isRunning {
                TargetHighlight(rect: geometry.rect(h).insetBy(dx: -4, dy: -4))
                    .transition(.opacity)
            }
            ForEach(ripples) { r in
                RippleView(point: geometry.point(r.point))
            }
            if let c = model.cursorPoint {
                AgentCursor(style: model.settings.appearance.cursorStyle, point: geometry.point(c), glideMs: model.cursorGlideMs)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .environment(\.theme, theme)
        .animation(theme.ease(0.35), value: model.agentActive)
        .animation(theme.spring(), value: model.annotations.count)
        .onChange(of: model.clickPulse) { _, _ in
            guard let c = model.cursorPoint else { return }
            let r = Ripple(point: c)
            ripples.append(r)
            Task { try? await Task.sleep(nanoseconds: 700_000_000); ripples.removeAll { $0.id == r.id } }
        }
    }
}

struct EdgeGlow: View {
    @Environment(\.theme) private var theme
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: theme.reduceMotion)) { t in
            let a = t.date.timeIntervalSinceReferenceDate * 40
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(AngularGradient(colors: theme.gradientColors + [theme.gradientColors[0]], center: .center, angle: .degrees(a)), lineWidth: 5)
                .blur(radius: 9)
                .opacity(0.85)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(AngularGradient(colors: theme.gradientColors + [theme.gradientColors[0]], center: .center, angle: .degrees(a)), lineWidth: 1.5)
                    .opacity(0.9))
        }
        .ignoresSafeArea()
    }
}

struct TargetHighlight: View {
    var rect: CGRect
    @Environment(\.theme) private var theme
    @State private var phase: CGFloat = 0
    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(theme.primary.opacity(0.10))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(theme.gradient, style: StrokeStyle(lineWidth: 2, dash: [7, 5], dashPhase: phase)))
            .shadow(color: theme.primary.opacity(0.55), radius: 10)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .animation(theme.spring(0.3), value: rect)
            .onAppear {
                guard !theme.reduceMotion else { return }
                withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = -24 }
            }
    }
}

struct RippleView: View {
    var point: CGPoint
    @Environment(\.theme) private var theme
    @State private var expanded = false
    var body: some View {
        Circle()
            .stroke(theme.gradient, lineWidth: expanded ? 0.5 : 3)
            .frame(width: expanded ? 56 : 10, height: expanded ? 56 : 10)
            .opacity(expanded ? 0 : 0.9)
            .position(point)
            .onAppear { withAnimation(.easeOut(duration: 0.55)) { expanded = true } }
    }
}

/// The agent's own pointer: visually distinct from the system cursor, with a lagging comet tail.
struct AgentCursor: View {
    var style: CursorStyle
    var point: CGPoint
    var glideMs: Double
    @Environment(\.theme) private var theme

    var body: some View {
        let d = max(0.08, glideMs / 1000)
        ZStack {
            if style == .comet && !theme.reduceMotion {
                ForEach(1..<5) { i in
                    Circle()
                        .fill(theme.gradientColors[i % theme.gradientColors.count])
                        .frame(width: CGFloat(16 - i * 3), height: CGFloat(16 - i * 3))
                        .blur(radius: CGFloat(i))
                        .opacity(0.5 - Double(i) * 0.1)
                        .position(point)
                        .animation(.timingCurve(0.4, 0, 0.2, 1, duration: d * (1 + Double(i) * 0.16)), value: point)
                }
            }
            head
                .position(point)
                .animation(theme.reduceMotion ? .linear(duration: 0.01) : .timingCurve(0.4, 0, 0.2, 1, duration: d), value: point)
        }
    }

    @ViewBuilder private var head: some View {
        switch style {
        case .arrow:
            Image(systemName: "cursorarrow")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(theme.gradient)
                .shadow(color: theme.primary.opacity(0.7), radius: 6)
                .offset(x: 6, y: 9)
        case .orb, .comet:
            ZStack {
                Circle().fill(theme.primary.opacity(0.25)).frame(width: 34, height: 34).blur(radius: 6)
                Circle().fill(theme.gradient).frame(width: 16, height: 16)
                Circle().strokeBorder(.white.opacity(0.9), lineWidth: 2).frame(width: 16, height: 16)
            }
            .shadow(color: theme.secondary.opacity(0.6), radius: 8)
        }
    }
}

/// Assist-mode guidance: highlights, circles, arrows and numbered labels.
struct AnnotationShape: View {
    var annotation: Annotation
    var index: Int
    var rect: CGRect
    @Environment(\.theme) private var theme
    @State private var drawn: CGFloat = 0
    @State private var pulse = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            switch annotation.shape {
            case .highlight:
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.primary.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.gradient, lineWidth: 2.5))
                    .shadow(color: theme.primary.opacity(pulse ? 0.8 : 0.3), radius: pulse ? 16 : 6)
                    .frame(width: rect.width + 10, height: rect.height + 10)
                    .position(x: rect.midX, y: rect.midY)
            case .circle:
                Ellipse()
                    .trim(from: 0, to: drawn)
                    .stroke(theme.gradient, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .frame(width: rect.width + 34, height: rect.height + 24)
                    .rotationEffect(.degrees(-4))
                    .position(x: rect.midX, y: rect.midY)
            case .arrow:
                ArrowPath(to: CGPoint(x: rect.minX - 4, y: rect.midY))
                    .trim(from: 0, to: drawn)
                    .stroke(theme.gradient, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            case .label:
                EmptyView()
            }
            if let text = annotation.text, !text.isEmpty {
                HStack(spacing: 6) {
                    Text("\(index)").font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white)
                        .frame(width: 18, height: 18).background(Circle().fill(theme.gradient))
                    Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(.primary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(GlassBackground(cornerRadius: 12))
                .fixedSize()
                .position(x: rect.midX, y: max(18, rect.minY - 26))
            }
        }
        .onAppear {
            withAnimation(theme.reduceMotion ? .linear(duration: 0.01) : .easeOut(duration: 0.6)) { drawn = 1 }
            if !theme.reduceMotion { withAnimation(.easeInOut(duration: 1.1).repeatForever()) { pulse = true } }
        }
    }
}

struct ArrowPath: Shape {
    var to: CGPoint
    func path(in _: CGRect) -> Path {
        let from = CGPoint(x: to.x - 130, y: to.y - 70)
        var p = Path()
        p.move(to: from)
        p.addQuadCurve(to: to, control: CGPoint(x: from.x + 20, y: to.y + 10))
        let angle = atan2(to.y - (to.y + 10), to.x - (from.x + 20))
        let len: CGFloat = 13
        p.move(to: to)
        p.addLine(to: CGPoint(x: to.x - len * cos(angle - .pi / 7), y: to.y - len * sin(angle - .pi / 7)))
        p.move(to: to)
        p.addLine(to: CGPoint(x: to.x - len * cos(angle + .pi / 7), y: to.y - len * sin(angle + .pi / 7)))
        return p
    }
}

/// Transparent, click-through windows over every display for live-mode overlays. They belong
/// to OpenDive, so screen capture excludes them and models never see them.
@MainActor
final class OverlayController {
    static let shared = OverlayController()
    private var windows: [NSWindow] = []

    func show() {
        if windows.isEmpty { build() }
        for w in windows { w.orderFrontRegardless() }
    }

    func hideIfIdle() {
        let m = AppModel.shared
        guard !m.isRunning, m.annotations.isEmpty else { return }
        for w in windows { w.orderOut(nil) }
    }

    func rebuild() {
        for w in windows { w.orderOut(nil) }
        windows = []
    }

    private func build() {
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let global = CGDisplayBounds(id)
            let w = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.level = .statusBar
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            w.isReleasedWhenClosed = false
            let view = OverlayView(geometry: OverlayGeometry(origin: global.origin, scale: 1), showEdgeGlow: true)
                .environment(AppModel.shared)
            w.contentView = NSHostingView(rootView: view)
            w.setFrame(screen.frame, display: false)
            windows.append(w)
        }
    }
}

import SwiftUI
import OpenDiveCore

/// The practice desktop: a simulated Mac with synthetic apps and data. Tasks run here by
/// default, so autonomous execution can be tried without touching the real machine.
struct SandboxView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.dashed").foregroundStyle(theme.gradient)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Practice desktop").font(.system(size: 13, weight: .semibold))
                    Text("Synthetic apps and data. Nothing on your Mac changes.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isRunning && model.target == .sandbox {
                    Chip(icon: "bolt.fill", text: "Agent acting", tint: theme.primary, filled: true).transition(.opacity)
                }
                Button { model.resetSandbox() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .disabled(model.isRunning)
                Button { PanelController.shared.show() } label: { Label("Command bar", systemImage: "command") }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            GeometryReader { g in
                let s = min(g.size.width / model.sandboxScreen.width, g.size.height / model.sandboxScreen.height)
                let w = model.sandboxScreen.width * s, h = model.sandboxScreen.height * s
                ZStack(alignment: .topLeading) {
                    if let img = model.sandboxImage {
                        Image(decorative: img, scale: 1).resizable().interpolation(.high).frame(width: w, height: h)
                    } else {
                        Rectangle().fill(Color.black.opacity(0.2)).frame(width: w, height: h).overlay(ProgressView())
                    }
                    OverlayView(geometry: OverlayGeometry(origin: .zero, scale: s), showEdgeGlow: model.target == .sandbox)
                        .frame(width: w, height: h)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
                .frame(width: g.size.width, height: g.size.height)
            }
            .padding(14)
        }
        .frame(minWidth: 720, minHeight: 500)
        .background(VisualEffect(material: .underWindowBackground, blending: .behindWindow))
        .environment(\.theme, theme)
        .animation(theme.ease(0.25), value: model.isRunning)
    }
}

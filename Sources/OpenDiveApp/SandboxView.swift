import SwiftUI
import OpenDiveCore

/// The practice desktop: a simulated Mac with synthetic apps and data. Tasks run here by
/// default, so autonomous execution can be tried without touching the real machine.
struct SandboxView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Lens(state: model.target == .sandbox ? model.companion : .idle, level: model.voice.levels.last ?? 0).frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Practice desktop").font(.system(size: 13.5, weight: .semibold))
                    Text("Synthetic apps and data. Nothing on your Mac changes.").font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                }
                Spacer()
                if model.isRunning && model.target == .sandbox {
                    HStack(spacing: 6) {
                        Circle().fill(model.companion.color).frame(width: 7, height: 7)
                        Text(model.companion.headline).font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(Capsule().fill(model.companion.color.opacity(0.14)))
                    .transition(.opacity)
                }
                Button { model.resetSandbox() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.depth(.secondary, compact: true))
                    .disabled(model.isRunning)
                Button { PanelController.shared.show() } label: { Label("Ask", systemImage: "command") }
                    .buttonStyle(.depth(.primary, compact: true))
            }
            .padding(.horizontal, 16).padding(.vertical, 11)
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
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Depth.hairline))
                .shadow(color: .black.opacity(0.28), radius: 16, y: 8)
                .frame(width: g.size.width, height: g.size.height)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .frame(minWidth: 720, minHeight: 500)
        .background(Depth.canvas)
        .environment(\.theme, theme)
        .animation(theme.ease(0.25), value: model.isRunning)
    }
}

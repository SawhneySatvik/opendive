import SwiftUI
import OpenDiveCore
import OpenDiveMac

/// The practice desktop: a simulated Mac with synthetic apps and data. Tasks run here by
/// default, so autonomous execution can be tried without touching the real machine.
struct SandboxView: View {
    @Environment(AppModel.self) private var model
    @State private var configureMLX = false

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Lens(state: model.target == .sandbox ? model.companion : .idle, level: model.voice.levels.last ?? 0).frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Practice desktop").font(.system(size: 13.5, weight: .semibold))
                    Text(model.multiAppPractice ? "Studio, Mixer, Editor, Reminders and Clock are simulated." : "Synthetic apps and data. Nothing on your Mac changes.").font(.system(size: 11.5)).foregroundStyle(Depth.text2)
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
                Button(model.practiceMLX == nil ? "Set up MLX" : "Disable MLX") {
                    if model.practiceMLX == nil { configureMLX = true }
                    else { model.setPracticeMLX(nil) }
                }
                .buttonStyle(.depth(.secondary, compact: true))
                .disabled(model.isRunning || model.preview != nil)
                .sheet(isPresented: $configureMLX) { PracticeMLXSetup() }
                Menu(model.multiAppPractice ? "Multi-app" : "Standard") {
                    Button("Reset to standard desktop") { model.resetSandbox(multiApp: false) }
                    Button("Reset to multi-app workspace") { model.resetSandbox(multiApp: true) }
                }
                .fixedSize()
                .disabled(model.isRunning || model.preview != nil)
                Button { model.resetSandbox() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
                    .buttonStyle(.depth(.secondary, compact: true))
                    .disabled(model.isRunning || model.preview != nil)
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
        .frame(minWidth: 780, minHeight: 500)
        .background(Depth.canvas)
        .environment(\.theme, theme)
        .animation(theme.ease(0.25), value: model.isRunning)
    }
}

/// Session-only opt-in. The trusted interpreter is started lazily, after the
/// normal deterministic path has declined an eligible practice task.
private struct PracticeMLXSetup: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var python = ""
    @State private var script = ""
    @State private var weights = ""
    @State private var trusted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Local MLX for practice").font(.headline)
            Text("Use rules first, then a local model for supported scaling and switch requests. This replaces cloud action models in practice until disabled or you quit. Live control, voice, Assist and reviewed plans are unchanged.")
            Text("Enter absolute paths. The model loads on first use and unloads after two idle minutes.")
            TextField("Python interpreter", text: $python)
            TextField("OpenDive mlx-plan.py", text: $script)
            TextField("Qwen3-1.7B-4bit weights directory", text: $weights)
            Toggle("I trust these files to run with my account permissions.", isOn: $trusted)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enable for practice") {
                    model.setPracticeMLX(ConstrainedMLX(python: URL(fileURLWithPath: python),
                                                       script: URL(fileURLWithPath: script),
                                                       weights: URL(fileURLWithPath: weights)))
                    dismiss()
                }
                .disabled(!trusted || model.isRunning || model.preview != nil ||
                          ![python, script, weights].allSatisfy { $0.hasPrefix("/") && $0.count > 1 })
            }
        }
        .textFieldStyle(.roundedBorder)
        .frame(width: 410)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
    }
}

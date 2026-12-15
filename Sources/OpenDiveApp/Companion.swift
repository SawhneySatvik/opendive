import SwiftUI
import OpenDiveCore

enum CompanionState: String, CaseIterable {
    case idle, listening, thinking, acting, waiting, paused, done, error

    var label: String {
        switch self {
        case .idle: "Ready"
        case .waiting: "Needs you"
        case .error: "Needs attention"
        default: rawValue.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .idle: "circle.hexagongrid.circle"
        case .listening: "waveform.circle.fill"
        case .thinking: "ellipsis.circle.fill"
        case .acting: "cursorarrow.click.2"
        case .waiting: "hand.raised.circle.fill"
        case .paused: "pause.circle.fill"
        case .done: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}

extension AppModel {
    var companion: CompanionState {
        if let snapshotState { return snapshotState }
        if confirmation != nil || preview != nil || (isRunning && phase == .waiting) { return .waiting }
        if isRunning && pausedReason != nil { return .paused }
        if voice.listening { return .listening }
        if isRunning { return phase == .executing ? .acting : .thinking }
        if voice.error != nil || previewError != nil || summary?.outcome == .failed || (summary == nil && !notes.isEmpty) { return .error }
        return summary?.outcome == .completed ? .done : .idle
    }
}

struct CommandPreview: Identifiable {
    let id = UUID()
    let instruction: String
    let steps: [String]
    let mode: InteractionMode
    let target: ControlTarget
    let expires: Date
}

struct PreviewCard: View {
    @Environment(AppModel.self) private var model
    let plan: CommandPreview
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Review · \(plan.target == .live ? "This Mac" : "Practice") · \(plan.mode.title)", systemImage: "list.number").bold()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                        Text("\(index + 1). \(step)").fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(164, CGFloat(plan.steps.count * 26 + 12)))
            Text("Risky actions still need confirmation.").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { model.cancelPreview() }.keyboardShortcut(.cancelAction)
                Spacer()
                Text(plan.expires, style: .timer).monospacedDigit().font(.caption)
                Button("Run plan") { model.approvePreview(plan.id) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: [.command])
                    .disabled(plan.mode != model.mode || plan.target != model.target)
            }
        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ListeningIndicator: View {
    @Environment(AppModel.self) private var model
    let deadline: Date
    var body: some View {
        HStack {
            Label("Hands-free", systemImage: "mic.fill").foregroundStyle(Theme.danger).bold()
            Text(deadline, style: .timer).monospacedDigit()
            Spacer()
            Button("End listening") { model.voice.cancel() }
        }.font(.callout).padding(10).background(.regularMaterial, in: Capsule())
    }
}

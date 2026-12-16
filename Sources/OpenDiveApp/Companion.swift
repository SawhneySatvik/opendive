import SwiftUI
import OpenDiveCore

enum CompanionState: String, CaseIterable {
    case idle, listening, thinking, acting, waiting, paused, stopped, done, error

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
        case .stopped: "stop.circle.fill"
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
        if voice.transcribing { return .thinking }
        if isRunning { return phase == .executing ? .acting : .thinking }
        if voice.error != nil || previewError != nil || summary?.outcome == .failed || (summary == nil && !notes.isEmpty) { return .error }
        if summary?.outcome == .cancelled { return .stopped }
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
        DepthCard(tint: Depth.azure, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "list.number").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Depth.azure))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Review the plan").font(.display(14))
                        Text("\(plan.steps.count) step\(plan.steps.count == 1 ? "" : "s") · \(plan.target == .live ? "This Mac" : "Practice desktop") · \(plan.mode.title)")
                            .font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                    }
                    Spacer()
                    Text(plan.expires, style: .timer).font(.system(size: 11, design: .monospaced)).foregroundStyle(Depth.text3)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(index + 1)").font(.system(size: 10.5, weight: .semibold).monospacedDigit()).foregroundStyle(Depth.azure)
                                    .frame(width: 16, alignment: .trailing)
                                Text(step).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: min(164, CGFloat(plan.steps.count * 24 + 8)))
                HStack(spacing: 8) {
                    Text("Risky steps still ask first.").font(.system(size: 11)).foregroundStyle(Depth.text3)
                    Spacer()
                    Button("Cancel") { model.cancelPreview() }.buttonStyle(.depth(.secondary, compact: true)).keyboardShortcut(.cancelAction)
                    Button("Run plan") { model.approvePreview(plan.id) }
                        .buttonStyle(.depth(.primary, compact: true)).keyboardShortcut(.return, modifiers: [.command])
                        .disabled(plan.mode != model.mode || plan.target != model.target)
                }
            }
        }
    }
}

struct ListeningIndicator: View {
    @Environment(AppModel.self) private var model
    let deadline: Date
    var body: some View {
        HStack(spacing: 10) {
            Waveform(levels: model.voice.levels, active: true).frame(width: 54, height: 18)
            Text("Listening hands-free").font(.system(size: 12.5, weight: .medium))
            Text(deadline, style: .timer).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Depth.text2)
            Spacer()
            Button("Done") { model.voice.cancel() }.buttonStyle(.depth(.secondary, compact: true))
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(height: 38)
        .background(Capsule().fill(Depth.azure.opacity(0.12)))
        .overlay(Capsule().strokeBorder(Depth.azure.opacity(0.35)))
    }
}

import SwiftUI
import OpenDiveCore
import OpenDiveMac

struct MenuBarIcon: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(nsImage: LensIcon.image(model.voice.listening ? .listening : model.companion))
            .accessibilityLabel("OpenDive, \(model.voice.transcribing ? "Processing speech" : model.companion.headline)")
            .task {
                guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) else { return }
                if !model.settings.onboardingComplete {
                    openWindow(id: "welcome")
                    NSApp.activate()
                }
            }
    }
}

/// The menu bar panel: who it is and what state it's in, one ask field, one card for the
/// current moment, then quiet controls.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @FocusState private var asking: Bool

    var body: some View {
        let theme = model.theme
        let blocking = model.confirmation != nil || model.preview != nil
        VStack(alignment: .leading, spacing: 14) {
            header
            AskField(focus: $asking, compact: true)
                .disabled(blocking)
            if blocking && model.isRunning {
                Button { model.stop() } label: { Label("Stop the task", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.depth(.danger, compact: true))
                    .keyboardShortcut(".", modifiers: .command)
            }
            if model.voice.transcribing {
                TranscriptionStatus()
            } else if model.voice.listening {
                Label(model.voice.partial.isEmpty ? (model.voice.usesCloudVoice && model.voice.deadline == nil
                      ? "Recording for Sarvam…" : "Listening on this Mac…") : model.voice.partial, systemImage: "waveform")
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(Depth.text)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if let end = model.voice.deadline {
                ListeningIndicator(deadline: end)
            } else if model.settings.voice.enabled && !model.voice.listening && !model.voice.transcribing && !blocking && !model.isRunning {
                Button { model.startListening(handsFree: true) } label: {
                    Label("Talk hands-free for \(model.settings.voice.handsFreeSeconds) s", systemImage: "waveform")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain).foregroundStyle(Depth.azure)
                .padding(.top, -6)
            }
            if let error = model.previewError ?? model.voice.error {
                Label(error, systemImage: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Depth.rose)
                    .fixedSize(horizontal: false, vertical: true)
            }
            context
                .transition(.asymmetric(insertion: .scale(scale: 0.97).combined(with: .opacity), removal: .opacity))
            if !blocking && !model.voice.listening && !model.voice.transcribing { controls }
            footer
        }
        .padding(16)
        .frame(width: 360)
        .background(Depth.surface)
        .environment(\.theme, theme)
        .tint(theme.primary)
        .animation(theme.spring(), value: model.companion)
        .animation(theme.spring(), value: model.activity.count)
        .onAppear { asking = !blocking }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Lens(state: model.companion, level: model.voice.levels.last ?? 0).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text("OpenDive").font(.display(14))
                HStack(spacing: 5) {
                    Circle().fill(model.companion.color).frame(width: 6, height: 6)
                    Text(statusLine).font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.interpolate)
                }
            }
            Spacer(minLength: 8)
            if model.settings.privacy.localOnly { Chip(icon: "lock.fill", text: "Local only", tint: Depth.mint) }
            IconButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Open the command bar") { PanelController.shared.show() }
        }
    }

    private var statusLine: String {
        let place = model.target == .live ? "This Mac" : "Practice"
        if model.voice.transcribing { return "Processing speech" }
        switch model.companion {
        case .idle: return "Ready · \(place)"
        case .listening: return "Listening…"
        case .thinking: return "Thinking · \(place)"
        case .acting: return "Working · \(place)"
        case .waiting: return model.preview != nil ? "Review the plan" : "Waiting for you"
        case .paused: return model.pausedReason ?? "Paused"
        case .done:
            if let s = model.summary { return "Done in \(Format.duration(s.durationMs))" }
            return "Done"
        case .stopped: return "Stopped"
        case .error: return "Needs attention"
        }
    }

    // MARK: Context card

    @ViewBuilder private var context: some View {
        if let plan = model.preview {
            PreviewCard(plan: plan)
        } else if let pending = model.confirmation {
            ConfirmationCard(pending: pending)
        } else if model.isRunning {
            LiveTaskCard(onInspect: inspect)
        } else if model.voice.listening || model.voice.transcribing {
            EmptyView()
        } else if let summary = model.summary {
            ResultCard(summary: summary, onInspect: inspect)
        } else {
            SuggestionsCard(focus: $asking)
        }
        if !model.annotations.isEmpty {
            Button("Clear guidance") { model.clearAnnotations(); OverlayController.shared.hideIfIdle() }
                .buttonStyle(.depth(.secondary, compact: true))
        }
    }

    // MARK: Controls

    private var controls: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 10) {
            ModePicker(selection: $model.mode).disabled(model.isRunning || model.voice.listening)
            Text(model.mode.explanation).font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                Menu {
                    Picker("Acts on", selection: $model.target) {
                        Label("Practice desktop", systemImage: "square.dashed").tag(ControlTarget.sandbox)
                        Label("This Mac", systemImage: "macwindow").tag(ControlTarget.live)
                    }.pickerStyle(.inline)
                } label: {
                    SettingRow(icon: "macwindow", title: "Acts on", value: model.target == .live ? "This Mac" : "Practice desktop",
                               warning: model.target == .live && !model.runtime.missingLivePermissions(mode: model.mode).isEmpty
                                ? "Needs permissions" : nil)
                }
                .menuStyle(.button).buttonStyle(.plain).disabled(model.isRunning)
                Divider().overlay(Depth.hairline).padding(.leading, 34)
                Menu { ModelMenuItems(openSettings: { openSettings(); NSApp.activate() }) } label: {
                    SettingRow(icon: "cpu", title: "Models", value: modelSummary.text, warning: modelSummary.warning)
                }
                .menuStyle(.button).buttonStyle(.plain).disabled(model.isRunning)
                if model.settings.budget.dailyUSD > 0 && !model.suiteSummary.isEmpty && !model.settings.privacy.localOnly {
                    Divider().overlay(Depth.hairline).padding(.leading, 34)
                    SpendRow()
                }
            }
            .background(RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous).fill(Depth.raised))
            .overlay(RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous).strokeBorder(Depth.hairline))
        }
    }

    private var modelSummary: (text: String, warning: String?) {
        let suite = model.runtime.suite(model.settings)
        if suite.isEmpty { return ("Rules only", model.settings.privacy.localOnly ? nil : "Add a model") }
        let names = [suite.semantic, suite.planner, suite.localVision].compactMap { $0?.descriptor.model }
            + [suite.computerUse?.descriptor.model].compactMap { $0 }
        let unique = Array(NSOrderedSet(array: names)) as? [String] ?? names
        let first = unique.first.map(Format.modelName) ?? "Rules only"
        return (unique.count > 1 ? "\(first) +\(unique.count - 1)" : first, nil)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 2) {
            FooterButton(symbol: "square.dashed", title: "Practice") { openWindow(id: "sandbox"); NSApp.activate() }
            FooterButton(symbol: "waveform.path.ecg", title: "Inspector") { inspect() }
            Menu {
                ForEach(model.history, id: \.self) { text in
                    Button(String(text.prefix(70))) { model.input = text; asking = true }
                }
                Divider()
                Button("Clear recents") { model.clearHistory() }
            } label: {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 12, weight: .medium)).foregroundStyle(Depth.text2)
                    .frame(width: 28, height: 26)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Recent instructions").accessibilityLabel("Recent instructions")
            .disabled(model.isRunning || model.history.isEmpty)
            Spacer()
            IconButton(symbol: "gearshape", help: "Settings") { openSettings(); NSApp.activate() }
            IconButton(symbol: "power", help: "Quit OpenDive") { NSApp.terminate(nil) }
        }
        .padding(.top, 2)
    }

    private func inspect() { openWindow(id: "inspector"); NSApp.activate() }
}

// MARK: - Pieces shared by the menu bar panel and the command bar

enum Format {
    static func duration(_ ms: Double) -> String {
        ms < 1000 ? "\(Int(ms)) ms" : (ms < 60_000 ? String(format: "%.1f s", ms / 1000) : String(format: "%d min %02d s", Int(ms / 60_000), Int(ms / 1000) % 60))
    }
    static func cost(_ usd: Double, known: Bool) -> String {
        guard known else { return "cost unknown" }
        return usd == 0 ? "free" : (usd < 0.01 ? String(format: "$%.4f", usd) : String(format: "$%.2f", usd))
    }
    /// "nvidia/nemotron-3.5-lightning-30b-a3b" → "nemotron-3.5-lightning-30b-a3b"; drops ":free".
    static func modelName(_ id: String) -> String {
        let last = id.split(separator: "/").last.map(String.init) ?? id
        return last.replacingOccurrences(of: ":free", with: "")
    }
}

/// The instruction field used by the panel and the command bar.
struct AskField: View {
    @Environment(AppModel.self) private var model
    var focus: FocusState<Bool>.Binding
    var compact = false
    var body: some View {
        @Bindable var model = model
        let empty = model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(spacing: 8) {
            TextField(placeholder, text: $model.input)
                .textFieldStyle(.plain)
                .font(.system(size: compact ? 14 : 19))
                .focused(focus)
                .disabled(model.voice.transcribing)
                .onSubmit { model.submit() }
                .accessibilityLabel("Instruction")
            if empty && !model.isRunning && compact, let key = HotkeyCenter.Hotkey(model.settings.hotkeys.summon)?.description {
                KeyHint(text: key)
            }
            MicButton()
            Button { model.submit() } label: {
                Image(systemName: "arrow.up").font(.system(size: 12, weight: .bold))
                    .foregroundStyle(empty ? Depth.text3 : model.theme.onPrimary)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(empty ? AnyShapeStyle(Depth.sunken) : AnyShapeStyle(model.theme.gradient)))
            }
            .buttonStyle(.plain).disabled(empty || model.voice.transcribing).help("Run (Return)").accessibilityLabel("Submit instruction")
        }
        .padding(.leading, 12).padding(.trailing, 8)
        .frame(height: compact ? 42 : 50)
        .background(RoundedRectangle(cornerRadius: Depth.Radius.field, style: .continuous).fill(Depth.raised))
        .overlay(RoundedRectangle(cornerRadius: Depth.Radius.field, style: .continuous)
            .strokeBorder(focus.wrappedValue ? model.theme.primary.opacity(0.55) : Depth.hairline, lineWidth: 1))
    }

    private var placeholder: String {
        if model.voice.transcribing { return "Waiting for transcript…" }
        if model.voice.listening { return "Listening…" }
        if model.isRunning { return "Add a correction, or say “stop”" }
        return model.mode == .assist ? "What do you need help finding?" : "Ask OpenDive to…"
    }
}

struct IconButton: View {
    var symbol: String
    var help: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? Depth.text : Depth.text2)
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}

struct FooterButton: View {
    var symbol: String
    var title: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(hover ? Depth.text : Depth.text2)
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.07 : 0)))
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// Four modes as one segmented control with a sliding selection.
struct ModePicker: View {
    @Binding var selection: InteractionMode
    @Environment(\.theme) private var theme
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 2) {
            ForEach(InteractionMode.allCases, id: \.self) { m in
                let on = m == selection
                Button { withAnimation(theme.spring()) { selection = m } } label: {
                    HStack(spacing: 5) {
                        Image(systemName: m.icon).font(.system(size: 10.5, weight: .semibold))
                        Text(m.shortTitle).font(.system(size: 12, weight: on ? .semibold : .medium))
                    }
                    .foregroundStyle(on ? Depth.text : Depth.text2)
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .background {
                        if on {
                            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Depth.surface)
                                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Depth.hairline))
                                .matchedGeometryEffect(id: "mode", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(m.title).accessibilityAddTraits(on ? .isSelected : [])
                .help(m.explanation)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Depth.sunken))
    }
}

struct SettingRow: View {
    var icon: String
    var title: String
    var value: String
    var warning: String?
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Depth.text2).frame(width: 18)
            Text(title).font(.system(size: 12.5)).foregroundStyle(Depth.text)
            Spacer(minLength: 8)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Depth.amber).lineLimit(1)
            } else {
                Text(value).font(.system(size: 12.5)).foregroundStyle(Depth.text2).lineLimit(1).truncationMode(.middle)
            }
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Depth.text3)
        }
        .padding(.horizontal, 12).frame(height: 36)
        .contentShape(Rectangle())
    }
}

struct SpendRow: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        let today = model.isRunning ? model.spend.dayUSD + model.taskCost : model.spend.dayUSD
        let limit = max(0.001, model.settings.budget.dailyUSD)
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 12, weight: .medium)).foregroundStyle(Depth.text2).frame(width: 18)
            Text("Spent today").font(.system(size: 12.5))
            Spacer()
            Capsule().fill(Depth.sunken).frame(width: 64, height: 5)
                .overlay(alignment: .leading) {
                    Capsule().fill(today / limit > 0.8 ? AnyShapeStyle(Depth.coral) : AnyShapeStyle(model.theme.gradient))
                        .frame(width: max(4, 64 * min(1, today / limit)), height: 5)
                }
            Text(String(format: "$%.2f of $%.0f", today, limit)).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Depth.text2)
        }
        .padding(.horizontal, 12).frame(height: 36)
        .accessibilityElement(children: .combine)
    }
}

/// Role assignments, shown as a menu from the Models row.
struct ModelMenuItems: View {
    @Environment(AppModel.self) private var model
    var openSettings: () -> Void
    var body: some View {
        ForEach(ModelRole.allCases) { role in
            Menu("\(role.title) — \(readiness(role))") {
                Button("Unassigned") { model.settings.roles[role] = nil }
                ForEach(model.settings.providers.filter { $0.enabled && $0.connectionIssue(model.settings.privacy, images: role == .localVision || role == .computerUse) == nil }) { e in
                    let ids = e.models.filter { CapabilityNegotiation.eligible(e, $0, for: role) }
                    if !ids.isEmpty {
                        Section(e.name) {
                            ForEach(ids, id: \.self) { id in
                                Button(Format.modelName(id)) { model.settings.roles[role] = ModelRef(provider: e.id, model: id) }
                            }
                        }
                    }
                }
            }
        }
        Divider()
        Button("Configure models…", action: openSettings)
    }

    private func readiness(_ role: ModelRole) -> String {
        guard let ref = model.settings.roles[role] else { return "unassigned" }
        guard let e = model.settings.provider(ref.provider), e.enabled else { return "provider off" }
        if e.connectionIssue(model.settings.privacy, images: role == .localVision || role == .computerUse) != nil { return "blocked" }
        let status = model.providerStatus[e.id]
        if e.needsKey && status?.hasKey != true { return "needs a \(e.name) key" }
        if status?.reachable == false { return "\(e.name) unavailable" }
        if !CapabilityNegotiation.eligible(e, ref.model, for: role) { return "incompatible" }
        return Format.modelName(ref.model)
    }
}

struct LiveTaskCard: View {
    @Environment(AppModel.self) private var model
    var onInspect: () -> Void
    var body: some View {
        DepthCard {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.instruction).font(.system(size: 13, weight: .medium)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Text(model.startedAt, style: .timer).font(.system(size: 11, design: .monospaced)).foregroundStyle(Depth.text3)
                }
                StageTrack(phase: model.phase)
                let steps = model.activity.filter { $0.kind == .action }.suffix(3)
                if !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(steps)) { StepRow(item: $0) }
                    }
                } else if let m = model.streamingMessage {
                    Text(m).font(.system(size: 12)).foregroundStyle(Depth.text2).lineLimit(2)
                }
                HStack(spacing: 8) {
                    Chip(icon: "arrow.triangle.branch", text: model.modelLabel.map(Format.modelName) ?? model.routeLabel ?? "Rules", tint: Depth.text2)
                    Spacer()
                    if model.confirmation == nil {
                        if model.pausedReason != nil {
                            Button("Resume") { model.resume() }.buttonStyle(.depth(.secondary, compact: true))
                        } else {
                            Button("Pause") { model.runtime.pause() }.buttonStyle(.depth(.secondary, compact: true))
                        }
                    }
                    Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                        .buttonStyle(.depth(.danger, compact: true))
                        .keyboardShortcut(".", modifiers: .command)
                }
            }
        }
    }
}

/// Look → Decide → Act → Check, with the current stage lit.
struct StageTrack: View {
    var phase: TaskPhase
    @Environment(\.theme) private var theme
    static let names = ["Look", "Decide", "Act", "Check"]
    var current: Int {
        switch phase {
        case .observing: 0
        case .executing: 2
        case .verifying: 3
        default: 1
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(Self.names.enumerated()), id: \.offset) { i, name in
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().fill(i == current ? AnyShapeStyle(theme.gradient) : AnyShapeStyle(i < current ? theme.primary.opacity(0.35) : Depth.sunken))
                        .frame(height: 3)
                    Text(name).font(.system(size: 10.5, weight: i == current ? .semibold : .medium))
                        .foregroundStyle(i == current ? Depth.text : Depth.text3)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .animation(theme.spring(), value: current)
        .accessibilityElement().accessibilityLabel("Stage: \(Self.names[current])")
    }
}

struct StepRow: View {
    var item: ActivityItem
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                switch item.status {
                case .running:
                    Circle().trim(from: 0, to: 0.7).stroke(theme.primary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                        .modifier(Spin(active: !theme.reduceMotion))
                case .ok: Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Depth.mint)
                case .failed: Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Depth.rose)
                case .blocked: Image(systemName: "hand.raised.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Depth.amber)
                case .neutral: Circle().fill(Depth.text3).frame(width: 4, height: 4)
                }
            }
            .frame(width: 14, height: 14)
            Text(item.title).font(.system(size: 12.5)).foregroundStyle(item.status == .blocked ? Depth.text2 : Depth.text).lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

struct ResultCard: View {
    @Environment(AppModel.self) private var model
    var summary: TaskSummaryInfo
    var onInspect: () -> Void
    var body: some View {
        let (title, color, symbol) = outcome
        DepthCard {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 9) {
                    Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(Color(light: 0xFFFFFF, dark: 0x06121A))
                        .frame(width: 20, height: 20).background(Circle().fill(color))
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(Format.duration(summary.durationMs)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Depth.text3)
                }
                Text(model.instruction).font(.system(size: 12.5)).foregroundStyle(Depth.text).lineLimit(2)
                if !summary.text.isEmpty && summary.outcome != .completed {
                    Text(summary.text).font(.system(size: 12)).foregroundStyle(Depth.text2).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                Text("\(summary.actions) step\(summary.actions == 1 ? "" : "s") · \(summary.modelCalls == 0 ? "no model calls" : "\(summary.modelCalls) model call\(summary.modelCalls == 1 ? "" : "s")") · \(Format.cost(summary.costUSD, known: summary.costKnown))")
                    .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Depth.text2)
                HStack(spacing: 8) {
                    Button { model.start(model.instruction) } label: { Label("Run again", systemImage: "arrow.clockwise") }
                        .buttonStyle(.depth(.secondary, compact: true))
                    Button("Details", action: onInspect).buttonStyle(.depth(.quiet, compact: true))
                    Spacer()
                }
            }
        }
    }

    private var outcome: (String, Color, String) {
        switch summary.outcome {
        case .completed: ("Done", Depth.mint, "checkmark")
        case .cancelled: ("Stopped", Depth.amber, "stop.fill")
        case .failed: ("Couldn't finish", Depth.rose, "exclamationmark")
        }
    }
}

struct SuggestionsCard: View {
    @Environment(AppModel.self) private var model
    var focus: FocusState<Bool>.Binding
    var body: some View {
        let practice = model.target == .sandbox
        let items = practice ? Array(ScenarioSuite.practiceExamples.prefix(4)) : Array(model.history.prefix(4))
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(practice ? "Try in the practice desktop" : "Recent").label(10)
                    .foregroundStyle(Depth.text2).padding(.leading, 4).padding(.bottom, 2)
                ForEach(items, id: \.self) { s in SuggestionRow(text: s) { model.input = s; model.submit() } }
            }
        }
    }
}

struct SuggestionRow: View {
    var text: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        let app = AppGlyph.for(text)
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: app.symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 24, height: 24).background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(app.color.gradient))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Depth.text).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "return").font(.system(size: 10, weight: .semibold)).foregroundStyle(Depth.text3).opacity(hover ? 1 : 0)
            }
            .padding(.horizontal, 6).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(hover ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// Picks an app-like glyph for an instruction, for suggestion rows and step lists.
enum AppGlyph {
    static func `for`(_ text: String) -> (symbol: String, color: Color) {
        let t = text.lowercased()
        if t.contains("mail") || t.contains("@") { return ("envelope.fill", Color(light: 0x1F7AE0, dark: 0x3D8BFF)) }
        if t.contains("settings") || t.contains("dark mode") { return ("gearshape.fill", Color(light: 0x6B7686, dark: 0x8A96A8)) }
        if t.contains("note") { return ("note.text", Color(light: 0xE2A400, dark: 0xF5B83D)) }
        if t.contains("file") || t.contains(".pdf") || t.contains("archive") { return ("folder.fill", Color(light: 0x2B9BEA, dark: 0x4FB0F5)) }
        if t.contains("signup") || t.contains("account") { return ("person.crop.square.fill", Color(light: 0x0B9C8F, dark: 0x22BFB0)) }
        return ("sparkle", Color(light: 0x0B9C8F, dark: 0x22BFB0))
    }
}

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var page = 0
    @State private var key = ""

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            ZStack {
                switch page {
                case 0: welcome.transition(.push(from: .trailing))
                case 1: models.transition(.push(from: .trailing))
                case 2: permissions.transition(.push(from: .trailing))
                default: ready.transition(.push(from: .trailing))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(32)
            HStack {
                HStack(spacing: 6) {
                    ForEach(0..<4) { i in Capsule().fill(i == page ? AnyShapeStyle(theme.gradient) : AnyShapeStyle(Color.secondary.opacity(0.3))).frame(width: i == page ? 18 : 6, height: 6) }
                }
                Spacer()
                if page > 0 { Button("Back") { withAnimation(theme.spring()) { page -= 1 } }.buttonStyle(.depth(.quiet)) }
                Button(page == 3 ? "Open the practice desktop" : "Continue") {
                    if page == 3 { finish() } else { withAnimation(theme.spring()) { page += 1 } }
                }
                .buttonStyle(.depth(.primary)).keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 620, height: 500)
        .background(OnboardingBackdrop())
        .environment(\.theme, theme)
        .tint(theme.primary)
        .animation(theme.spring(), value: page)
    }

    var welcome: some View {
        VStack(spacing: 18) {
            Lens(state: .thinking).frame(width: 92, height: 92).padding(.bottom, 4)
            Text("Say it. Your Mac does it.").font(.display(28)).tracking(-0.6).multilineTextAlignment(.center)
            Text("Ask in words or out loud. OpenDive shows each step as it works, and asks before anything you can't undo.")
                .font(.system(size: 14.5)).foregroundStyle(Depth.text2).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 470)
            VStack(alignment: .leading, spacing: 12) {
                principle("hand.raised.fill", "You stay in control", "Move the mouse or press Esc twice and it stops at once. It never resumes on its own.")
                principle("cpu", "Any model you like", "Claude, OpenAI, Gemini, OpenRouter, NVIDIA, or a model running on this Mac.")
                principle("checkmark.shield.fill", "Careful by default", "Starts in a practice desktop. Sending, deleting, buying and security changes always ask first.")
            }
            .padding(.top, 8)
        }
    }

    func principle(_ icon: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(model.theme.primary)
                .frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(model.theme.primary.opacity(0.13)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(body).font(.system(size: 12)).foregroundStyle(Depth.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 460, alignment: .leading)
    }

    var models: some View {
        @Bindable var model = model
        let ollama = model.providerStatus["ollama"] ?? ProviderStatus()
        return VStack(alignment: .leading, spacing: 16) {
            Text("Choose your models").font(.system(size: 22, weight: .bold))
            HStack(alignment: .top, spacing: 14) {
                card(icon: "desktopcomputer", title: "On this Mac", lines: [
                    "Ollama: " + (ollama.reachable == true ? "\(ollama.discovered.count) model(s)" : "not running"),
                    "Apple on-device: " + (model.appleModel.available ? "ready" : model.appleModel.reason),
                ], footer: "Private and free. Small models handle simple, accessible apps well.")
                card(icon: "cloud", title: "Cloud", lines: [
                    "Claude, OpenAI, Gemini, OpenRouter, NVIDIA",
                    "Native computer use and stronger planning",
                ], footer: "Bring your own key; stored in your Keychain.") {
                    HStack {
                        SecureField("Anthropic API key (optional)", text: $key).textFieldStyle(.roundedBorder)
                        Button("Save") { if let e = model.settings.provider("anthropic") { model.saveKey(key, for: e); key = "" } }.disabled(key.isEmpty)
                    }
                }
            }
            Toggle("Local only — never send anything off this Mac", isOn: $model.settings.privacy.localOnly).toggleStyle(.switch)
            Button("Refresh local servers") { Task { await model.refreshProviders(probe: true) } }.buttonStyle(.link)
        }
        .task { await model.refreshProviders(probe: true) }
    }

    func card<Extra: View>(icon: String, title: String, lines: [String], footer: String, @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.system(size: 14, weight: .semibold))
            ForEach(lines, id: \.self) { Text($0).font(.system(size: 12)) }
            extra()
            Spacer(minLength: 0)
            Text(footer).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 170, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous).fill(Depth.surface))
        .overlay(RoundedRectangle(cornerRadius: Depth.Radius.card, style: .continuous).strokeBorder(Depth.hairline))
    }

    var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Permissions, when you want them").font(.system(size: 22, weight: .bold))
            Text("The practice desktop needs none. To let OpenDive act on your Mac, grant these when you're ready — macOS asks only when you click.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            PermissionsPane().frame(height: 300)
        }
    }

    var ready: some View {
        VStack(spacing: 16) {
            Lens(state: .done).frame(width: 72, height: 72)
            Text("You're set").font(.display(24)).tracking(-0.4)
            Text("Press \(HotkeyCenter.Hotkey(model.settings.hotkeys.summon)?.description ?? "⌥Space") anywhere to open the command bar. Hold \(HotkeyCenter.Hotkey(model.settings.hotkeys.pushToTalk)?.description ?? "") to talk.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            SuggestionChip(text: "Turn on Dark Mode in System Settings") {}.allowsHitTesting(false).padding(.top, 6)
            Text("Try it first in the practice desktop: synthetic apps, nothing real changes.").font(.system(size: 12)).foregroundStyle(Depth.text3)
        }
    }

    func finish() {
        model.settings.onboardingComplete = true
        dismissWindow(id: "welcome")
        openWindow(id: "sandbox")
        PanelController.shared.show()
    }
}

/// Paper with its tooth and a printed halftone corner in the second plate behind the onboarding content.
struct OnboardingBackdrop: View {
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Depth.canvas
            Halftone(spacing: 12, radius: 4, color: Depth.highlighter, fade: true).opacity(scheme == .dark ? 0.2 : 0.5)
            Halftone(spacing: 12, radius: 3.2, color: Depth.ember, fade: true).opacity(scheme == .dark ? 0.12 : 0.18)
                .scaleEffect(x: -1, y: -1)
            Halftone(spacing: 5, radius: 0.5, color: Depth.ink).opacity(0.06)
        }
    }
}

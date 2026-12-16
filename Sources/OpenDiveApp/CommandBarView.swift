import SwiftUI
import OpenDiveCore
import OpenDiveMac

/// The floating command bar (⌥Space): Spotlight-scale input, then the task as plain-language
/// steps. Router diagnostics appear only in Research mode.
struct CommandBarView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var inputFocused: Bool
    @State private var appeared = false

    var body: some View {
        let theme = model.theme
        VStack(spacing: 0) {
            inputRow
            voice
            do {
                Rectangle().fill(Depth.hairline).frame(height: 1)
                VStack(alignment: .leading, spacing: 10) {
                    if let plan = model.preview { PreviewCard(plan: plan) }
                    if let error = model.previewError {
                        Label(error, systemImage: "exclamationmark.circle.fill").font(.system(size: 12.5)).foregroundStyle(Depth.rose)
                    }
                    if let c = model.confirmation {
                        ConfirmationCard(pending: c)
                            .transition(.asymmetric(insertion: .scale(scale: 0.97).combined(with: .opacity), removal: .opacity))
                    }
                    if let reason = model.pausedReason, model.isRunning {
                        PausedBanner(reason: reason).transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if model.hasDraft {
                        DraftRouteView()
                    } else if model.preview == nil {
                        if !visibleActivity.isEmpty { StepTimeline(items: visibleActivity) }
                        if let s = model.summary, !model.isRunning { SummaryCard(summary: s) }
                        if model.activity.isEmpty && !model.isRunning && !model.voice.listening && !model.voice.transcribing { IdleSuggestions() }
                    }
                }
                .padding(14)
            }
            Rectangle().fill(Depth.hairline).frame(height: 1)
            FooterBar().padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: CGFloat(model.settings.appearance.panelWidth))
        .background(GlassBackground())
        .overlay {
            if model.agentActive {
                RoundedRectangle(cornerRadius: Depth.Radius.panel, style: .continuous)
                    .strokeBorder(theme.angular, lineWidth: 1.5).opacity(0.85).allowsHitTesting(false)
            }
        }
        .scaleEffect(appeared ? 1 : 0.97)
        .opacity(appeared ? 1 : 0)
        .environment(\.theme, theme)
        .tint(theme.primary)
        .animation(theme.spring(), value: model.activity.count)
        .animation(theme.spring(), value: model.confirmation?.id)
        .animation(theme.spring(), value: model.pausedReason)
        .animation(theme.spring(), value: model.summary)
        .animation(theme.spring(), value: model.voice.listening)
        .onAppear {
            withAnimation(theme.spring(0.3)) { appeared = true }
            inputFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openDiveFocusInput)) { _ in inputFocused = true }
    }

    /// Steps shown to the user. Rule diagnostics, routes and finished thoughts only in Research mode.
    private var visibleActivity: [ActivityItem] {
        let research = model.mode == .research
        return model.activity.enumerated().compactMap { i, item in
            switch item.kind {
            case .action, .warning, .error: return item
            case .user: return i == 0 ? nil : item
            case .thinking: return research || item.status == .running ? item : nil
            case .info, .route: return research ? item : nil
            case .done: return nil
            }
        }
    }

    /// Stop stays enabled while a confirmation or plan review is open.
    private var inputRow: some View {
        @Bindable var model = model
        let blocking = model.confirmation != nil || model.preview != nil
        return HStack(spacing: 12) {
            Lens(state: model.companion, level: model.voice.levels.last ?? 0).frame(width: 26, height: 26)
            ZStack(alignment: .leading) {
                if model.input.isEmpty {
                    Text(placeholder).font(.system(size: 20)).foregroundStyle(Depth.text3).lineLimit(1)
                }
                TextField("", text: $model.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 20))
                    .focused($inputFocused)
                    .disabled(model.voice.transcribing)
                    .onSubmit { model.submit() }
                    .accessibilityLabel("Instruction")
            }
            .disabled(blocking)
            if model.voice.listening {
                Waveform(levels: model.voice.levels, active: true).frame(width: 96).transition(.opacity)
            }
            MicButton().disabled(blocking)
            ModeMenu()
            if model.isRunning {
                StopButton()
            } else {
                let empty = model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(empty ? Depth.text3 : model.theme.onPrimary)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(empty ? AnyShapeStyle(Depth.sunken) : AnyShapeStyle(model.theme.gradient)))
                }
                .buttonStyle(.plain).disabled(empty || model.voice.transcribing).help("Run (Return)").accessibilityLabel("Submit instruction")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 64)
    }

    private var placeholder: String {
        if model.voice.transcribing { return "Waiting for transcript…" }
        if model.voice.listening { return "Listening…" }
        if model.isRunning { return "Add a correction, or say “stop”" }
        return model.mode == .assist ? "What do you need help finding?" : "What should OpenDive do?"
    }

    @ViewBuilder private var voice: some View {
        if let end = model.voice.deadline { ListeningIndicator(deadline: end).padding(.horizontal, 14).padding(.bottom, 10) }
        if model.voice.transcribing {
            TranscriptionStatus().padding(.horizontal, 16).padding(.bottom, 10)
        }
        if model.voice.listening || !model.voice.partial.isEmpty || model.voice.error != nil {
            HStack(spacing: 8) {
                if let e = model.voice.error {
                    Image(systemName: "mic.slash").foregroundStyle(Depth.amber)
                    Text(e).font(.system(size: 12.5)).foregroundStyle(Depth.text2).lineLimit(2)
                } else {
                    Circle().fill(model.voice.speaking ? Depth.azure : Depth.text3).frame(width: 7, height: 7)
                    Text(model.voice.partial.isEmpty ? (model.settings.voice.holdToTalk ? "Hold to talk, release to send" : "Speak now, click the mic to send") : model.voice.partial)
                        .font(.system(size: 13.5)).italic(model.voice.partial.isEmpty)
                        .foregroundStyle(model.voice.partial.isEmpty ? Depth.text2 : Depth.text)
                        .lineLimit(2).contentTransition(.interpolate)
                }
                Spacer()
            }
            .padding(.leading, 54).padding(.trailing, 16).padding(.bottom, 10)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        if !model.voice.interpretation.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(Depth.azure)
                ForEach(Array(model.voice.interpretation.enumerated()), id: \.offset) { i, step in
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(Depth.text3) }
                    Text(step).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Depth.text2)
                }
                Spacer()
            }
            .padding(.leading, 54).padding(.bottom, 10)
            .transition(.opacity)
        }
    }
}

/// Compatibility wrapper: every companion drawing is the Lens.
struct AgentOrb: View {
    var active: Bool
    var listening: Bool
    var state: CompanionState = .idle
    @Environment(AppModel.self) private var model
    var body: some View {
        Lens(state: listening ? .listening : (state == .idle && active ? .thinking : state),
             level: model.voice.levels.last ?? 0)
    }
}

struct TranscriptionStatus: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack {
            Label("Transcribing with Sarvam…", systemImage: "waveform")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Depth.text)
            Spacer()
            Button("Cancel") { model.voice.cancel() }
                .accessibilityLabel("Cancel transcription")
                .buttonStyle(.depth(.secondary, compact: true))
                .keyboardShortcut(.cancelAction)
        }
    }
}

struct MicButton: View {
    @Environment(AppModel.self) private var model
    @State private var hover = false
    var body: some View {
        let on = model.voice.listening
        Button { model.toggleListening() } label: {
            Image(systemName: on ? "mic.fill" : "mic")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Depth.onPlate : (hover ? Depth.text : Depth.text2))
                .frame(width: 28, height: 28)
                .background(Circle().fill(on ? AnyShapeStyle(Depth.azure) : AnyShapeStyle(Color.primary.opacity(hover ? 0.08 : 0.0))))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel(on ? "End listening" : "Start voice command")
        .disabled(!model.settings.voice.enabled || model.voice.transcribing)
        .help("Voice (\(HotkeyCenter.Hotkey(model.settings.hotkeys.pushToTalk)?.description ?? ""))")
    }
}

struct StopButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill") }
            .buttonStyle(.depth(.danger))
            .help("Stop now (⎋⎋ or \(HotkeyCenter.Hotkey(model.settings.hotkeys.emergencyStop)?.description ?? ""))")
            .keyboardShortcut(".", modifiers: .command)
    }
}

struct ModeMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Menu {
            ForEach(InteractionMode.allCases, id: \.self) { m in
                Button { model.mode = m } label: { Label(m.title, systemImage: m.icon) }
            }
            Divider()
            Menu("Architecture") {
                Button { model.architectureOverride = nil } label: {
                    Label("Default (\(model.settings.execution.architecture.title))", systemImage: model.architectureOverride == nil ? "checkmark" : "")
                }
                ForEach(Architecture.allCases) { a in
                    Button { model.architectureOverride = a } label: { Label(a.title, systemImage: model.architectureOverride == a ? "checkmark" : "") }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: model.mode.icon).font(.system(size: 10.5, weight: .semibold))
                Text(model.mode.title).font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Depth.text3)
            }
            .foregroundStyle(Depth.text)
            .padding(.horizontal, 10).frame(height: 28)
            .background(Capsule().fill(Depth.sunken))
            .overlay(Capsule().strokeBorder(Depth.hairline))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.isRunning)
        .help(model.mode.explanation)
    }
}

/// The task as a vertical list of steps joined by a thin rail.
struct StepTimeline: View {
    @Environment(AppModel.self) private var model
    var items: [ActivityItem]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !model.instruction.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: AppGlyph.for(model.instruction).symbol).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Depth.text2)
                    Text(model.instruction).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if model.isRunning {
                        Text(model.startedAt, style: .timer).font(.system(size: 11, design: .monospaced)).foregroundStyle(Depth.text3)
                    }
                }
                .padding(.bottom, 10)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            ActivityRow(item: item, research: model.mode == .research, last: i == items.count - 1)
                                .id(item.id)
                                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                        }
                    }
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                .scrollIndicators(.never)
                .onChange(of: items.count) { _, _ in
                    if let last = items.last { withAnimation(model.theme.spring()) { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
        }
    }
}

struct ActivityRow: View {
    var item: ActivityItem
    var research: Bool
    var last: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(tint.opacity(item.status == .running ? 0.0 : 0.14)).frame(width: 20, height: 20)
                    if item.status == .running {
                        Circle().trim(from: 0, to: 0.7).stroke(theme.gradient, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                            .frame(width: 18, height: 18).modifier(Spin(active: !theme.reduceMotion))
                    }
                    Image(systemName: statusIcon).font(.system(size: 9, weight: .bold)).foregroundStyle(tint)
                        .contentTransition(.symbolEffect(.replace.downUp))
                        .symbolEffect(.bounce, value: item.status == .ok)
                }
                .frame(width: 20, height: 20)
                if !last { Rectangle().fill(Depth.hairline).frame(width: 1.5).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: item.kind == .user ? .semibold : .regular))
                    .foregroundStyle(item.status == .blocked ? Depth.text2 : Depth.text)
                    .shimmer(item.status == .running && item.kind == .thinking && !theme.reduceMotion)
                    .lineLimit(2)
                if let d = item.detail, research || item.status == .failed || item.status == .blocked || item.kind == .user {
                    Text(d).font(.system(size: 11.5)).foregroundStyle(Depth.text2).lineLimit(2)
                }
            }
            .padding(.top, 1)
            .padding(.bottom, last ? 0 : 12)
            Spacer(minLength: 6)
            if research, let l = item.latencyMs {
                Text(Format.duration(max(l, 1))).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Depth.text3).padding(.top, 2)
            }
        }
    }

    private var statusIcon: String {
        switch item.status {
        case .ok where item.kind == .action: return "checkmark"
        case .failed: return item.kind == .error ? "exclamationmark" : "xmark"
        case .blocked: return "hand.raised.fill"
        default: return item.icon
        }
    }

    private var tint: Color {
        switch item.status {
        case .ok: return item.kind == .thinking ? Depth.azure : Depth.mint
        case .failed: return Depth.rose
        case .blocked: return Depth.amber
        case .running: return theme.primary
        case .neutral:
            switch item.kind {
            case .warning: return Depth.amber
            case .error: return Depth.rose
            case .route: return Depth.azure
            default: return Depth.text2
            }
        }
    }
}

struct Spin: ViewModifier {
    var active: Bool
    @State private var angle = 0.0
    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(angle)).onAppear {
            guard active else { return }
            withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { angle = 360 }
        }
    }
}

/// Asks before a consequential step. Timing out declines.
struct ConfirmationCard: View {
    var pending: PendingConfirmation
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let r = pending.request
        let high = r.risk >= .high
        let step = model.activity.first { $0.actionID == r.actionID }?.title ?? r.summary
        DepthCard(tint: Depth.coral, padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 24, height: 24).background(Circle().fill(Depth.coral))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Allow this step?").font(.display(14))
                        Text(high ? "High risk: it may be hard to undo" : "Needs your OK").font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                    }
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        let left = max(0, Int(r.timeoutSeconds - t.date.timeIntervalSince(pending.started)))
                        ZStack {
                            Circle().stroke(Depth.coral.opacity(0.2), lineWidth: 2.5)
                            Circle().trim(from: 0, to: CGFloat(left) / CGFloat(max(1, r.timeoutSeconds)))
                                .stroke(Depth.coral, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                                .animation(.linear(duration: 1), value: left)
                            Text("\(left)").font(.system(size: 9.5, weight: .semibold).monospacedDigit()).foregroundStyle(Depth.text2)
                        }
                        .frame(width: 26, height: 26)
                        .accessibilityLabel("\(left) seconds left")
                    }
                }
                Text(step).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Depth.sunken))
                if !r.reasons.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(r.reasons.prefix(3), id: \.self) { reason in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Circle().fill(Depth.coral.opacity(0.7)).frame(width: 4, height: 4).offset(y: -2)
                                Text(reason.prefix(1).uppercased() + reason.dropFirst()).font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text("Timeout denies.").font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                    Spacer()
                    Button("Deny") { model.resolveConfirmation(false) }
                        .buttonStyle(.depth(.secondary, compact: true)).keyboardShortcut(.cancelAction)
                    Button("Allow once") { model.resolveConfirmation(true) }
                        .buttonStyle(.depth(high ? .danger : .primary, compact: true))
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Allow only this step (⌘ Return)")
                        .accessibilityHint("Command Return allows this step. Escape denies it.")
                }
            }
        }
    }
}

struct PausedBanner: View {
    var reason: String
    @Environment(AppModel.self) private var model
    var body: some View {
        DepthCard(tint: Depth.amber) {
            HStack(spacing: 10) {
                Lens(state: .paused).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text("You have control").font(.display(13))
                    Text("\(reason). OpenDive never resumes on its own.").font(.system(size: 11.5)).foregroundStyle(Depth.text2)
                }
                Spacer()
                Button("Stop") { model.stop() }.buttonStyle(.depth(.secondary, compact: true))
                Button("Resume") { model.resume() }.buttonStyle(.depth(.primary, compact: true))
            }
        }
    }
}

/// One line under a finished task: outcome, time, steps, model calls, cost.
struct SummaryCard: View {
    @Environment(AppModel.self) private var model
    var summary: TaskSummaryInfo
    var body: some View {
        let (title, color, symbol): (String, Color, String) = switch summary.outcome {
        case .completed: ("Done", Depth.mint, "checkmark")
        case .cancelled: ("Stopped", Depth.amber, "stop.fill")
        case .failed: ("Couldn't finish", Depth.rose, "exclamationmark")
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(Depth.onPlate)
                    .frame(width: 20, height: 20).background(Circle().fill(color))
                Text("\(title) in \(Format.duration(summary.durationMs))").font(.display(13))
                Text("·").foregroundStyle(Depth.text3)
                Text("\(summary.actions) step\(summary.actions == 1 ? "" : "s") · \(summary.modelCalls == 0 ? "no model calls" : "\(summary.modelCalls) model call\(summary.modelCalls == 1 ? "" : "s")") · \(Format.cost(summary.costUSD, known: summary.costKnown))")
                    .font(.data(11)).foregroundStyle(Depth.text2)
                Spacer()
                Chip(icon: "point.3.connected.trianglepath.dotted", text: summary.architecture.title, tint: Depth.text2)
            }
            if summary.outcome != .completed && !summary.text.isEmpty {
                Text(summary.text).font(.system(size: 12.5)).foregroundStyle(Depth.text2).fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 30)
            }
            if summary.outcome != .completed || model.mode == .research {
                ForEach(model.notes.prefix(2), id: \.self) { n in
                    Label(n, systemImage: "info.circle").font(.system(size: 11.5)).foregroundStyle(Depth.text3).padding(.leading, 30)
                }
            }
        }
    }
}

struct IdleSuggestions: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let practice = model.target == .sandbox
            let items = practice ? ScenarioSuite.practiceExamples : Array(model.history.prefix(5))
            if !items.isEmpty {
                Text(practice ? "Try in the practice desktop" : "Recent").label(10)
                FlowLayout(spacing: 6) {
                    ForEach(items, id: \.self) { s in SuggestionChip(text: s) { model.input = s; model.submit() } }
                }
            }
            if model.suiteSummary.isEmpty && !model.settings.privacy.localOnly {
                Label("Rules only. Add a model in Settings for open-ended tasks.", systemImage: "info.circle")
                    .font(.system(size: 11.5)).foregroundStyle(Depth.text3).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SuggestionChip: View {
    var text: String
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        let app = AppGlyph.for(text)
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: app.symbol).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 18, height: 18).background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(app.color.gradient))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Depth.text).lineLimit(1)
            }
            .padding(.leading, 5).padding(.trailing, 11).frame(height: 30)
            .background(Capsule().fill(hover ? Depth.sunken : Depth.raised))
            .overlay(Capsule().strokeBorder(Depth.hairline))
        }
        .buttonStyle(.plain).onHover { hover = $0 }
    }
}

struct FooterBar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Picker("", selection: $model.target) {
                Text("Practice").tag(ControlTarget.sandbox)
                Text("This Mac").tag(ControlTarget.live)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 160).controlSize(.small)
            .disabled(model.isRunning)
            .help("Practice: a simulated desktop with sample files. This Mac: your real apps.")
            if model.target == .sandbox {
                IconButton(symbol: "rectangle.on.rectangle", help: "Show the practice desktop") { openWindow(id: "sandbox") }
            }
            if !model.hasDraft && model.preview == nil {
                if let m = model.modelLabel { Chip(icon: "cpu", text: Format.modelName(m.replacingOccurrences(of: " · ", with: "/")), tint: Depth.text2) }
                else if let r = model.routeLabel { Chip(icon: "arrow.triangle.branch", text: r, tint: Depth.text2) }
            }
            if model.mode == .research {
                if let p = model.perceptionMs { Chip(icon: "eye", text: Format.duration(max(p, 1))) }
                if let m = model.lastModelMs { Chip(icon: "sparkles", text: Format.duration(m)) }
            }
            if model.settings.privacy.localOnly { Chip(icon: "lock.fill", text: "Local only", tint: Depth.mint) }
            Spacer()
            if model.taskCost > 0 { Text(String(format: "$%.4f", model.taskCost)).font(.system(size: 11, design: .monospaced)).foregroundStyle(Depth.text2) }
            IconButton(symbol: "waveform.path.ecg", help: "Research inspector") { openWindow(id: "inspector") }
            IconButton(symbol: "gearshape", help: "Settings") { openSettings(); NSApp.activate() }
        }
        .font(.system(size: 12))
    }
}

/// Wrapping horizontal layout for suggestion chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW, x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

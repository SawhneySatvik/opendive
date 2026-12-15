import SwiftUI
import OpenDiveCore
import OpenDiveMac

struct CommandBarView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var inputFocused: Bool
    @State private var appeared = false

    var body: some View {
        @Bindable var model = model
        let theme = model.theme
        VStack(spacing: 0) {
            inputRow.disabled(model.confirmation != nil || model.preview != nil)
            if let end = model.voice.deadline { ListeningIndicator(deadline: end).padding(.horizontal, 14) }
            if let plan = model.preview { PreviewCard(plan: plan).padding(.horizontal, 14) }
            if let error = model.previewError { Text(error).foregroundStyle(.red).font(.callout) }
            if model.voice.listening || !model.voice.partial.isEmpty || model.voice.error != nil { voiceRow.transition(.opacity.combined(with: .move(edge: .top))) }
            if !model.voice.interpretation.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(model.theme.secondary)
                    ForEach(Array(model.voice.interpretation.enumerated()), id: \.offset) { i, step in
                        if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(.tertiary) }
                        Text(step).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 54).padding(.bottom, 8)
                .transition(.opacity)
            }
            if let c = model.confirmation {
                ConfirmationCard(pending: c).padding(.horizontal, 14).padding(.top, 6)
                    .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
            }
            if let reason = model.pausedReason, model.isRunning {
                PausedBanner(reason: reason).padding(.horizontal, 14).padding(.top, 6).transition(.move(edge: .top).combined(with: .opacity))
            }
            if !model.activity.isEmpty {
                ActivityList().padding(.top, 4).transition(.opacity)
            }
            if let s = model.summary, !model.isRunning {
                SummaryCard(summary: s).padding(.horizontal, 14).padding(.top, 4).transition(.scale(scale: 0.97).combined(with: .opacity))
            }
            if !model.notes.isEmpty && !model.isRunning {
                NotesView(notes: model.notes).padding(.horizontal, 14).padding(.top, 6)
            }
            if model.activity.isEmpty && !model.isRunning && model.preview == nil {
                IdleSuggestions().padding(.horizontal, 14).padding(.top, 2)
            }
            FooterBar().padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: CGFloat(model.settings.appearance.panelWidth))
        .background(GlassBackground())
        .overlay(alignment: .top) {
            if model.agentActive {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(theme.angular, lineWidth: 1.5)
                    .opacity(0.8)
                    .allowsHitTesting(false)
            }
        }
        .scaleEffect(appeared ? 1 : 0.97)
        .opacity(appeared ? 1 : 0)
        .environment(\.theme, theme)
        .animation(theme.spring(), value: model.activity.count)
        .animation(theme.spring(), value: model.confirmation?.id)
        .animation(theme.spring(), value: model.pausedReason)
        .animation(theme.spring(), value: model.summary)
        .animation(theme.spring(), value: model.voice.listening)
        .onAppear {
            withAnimation(theme.spring(0.34)) { appeared = true }
            inputFocused = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openDiveFocusInput)) { _ in inputFocused = true }
    }

    private var inputRow: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            AgentOrb(active: model.isRunning, listening: model.voice.listening, state: model.companion).frame(width: 26, height: 26)
            ZStack(alignment: .leading) {
                if model.input.isEmpty {
                    Text(placeholder).font(.system(size: 19, weight: .regular)).foregroundStyle(.secondary.opacity(0.8)).lineLimit(1)
                }
                TextField("", text: $model.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 19, weight: .regular))
                    .focused($inputFocused)
                    .onSubmit { model.submit() }
            }
            if model.voice.listening {
                Waveform(levels: model.voice.levels, active: true).frame(width: 110).transition(.opacity)
            }
            MicButton()
            ModeMenu()
            if model.isRunning {
                StopButton()
            } else {
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(model.theme.gradient).opacity(model.input.isEmpty ? 0.35 : 1))
                }
                .buttonStyle(.plain)
                .disabled(model.input.isEmpty)
                .help("Run (Return)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var placeholder: String {
        if model.voice.listening { return "Listening…" }
        if model.isRunning { return "Add a correction, or say “stop”…" }
        switch model.mode {
        case .assist: return "What do you need help finding?"
        default: return "What should OpenDive do?"
        }
    }

    private var voiceRow: some View {
        HStack(spacing: 8) {
            if let e = model.voice.error {
                Image(systemName: "mic.slash").foregroundStyle(Theme.warning)
                Text(e).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            } else {
                Circle().fill(model.voice.speaking ? Theme.danger : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                Text(model.voice.partial.isEmpty ? (model.settings.voice.holdToTalk ? "Hold to talk — release to send" : "Speak now — click the mic to send") : model.voice.partial)
                    .font(.system(size: 13, weight: .regular)).italic(model.voice.partial.isEmpty)
                    .foregroundStyle(model.voice.partial.isEmpty ? .secondary : .primary)
                    .lineLimit(2)
                    .contentTransition(.interpolate)
            }
            Spacer()
        }
        .padding(.horizontal, 54)
        .padding(.bottom, 8)
    }
}

/// The agent's "presence": a softly rotating gradient orb that pulses while working or listening.
struct AgentOrb: View {
    var active: Bool
    var listening: Bool
    var state: CompanionState = .idle
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: theme.reduceMotion || !(active || listening))) { t in
            let time = t.date.timeIntervalSinceReferenceDate
            let pulse = (active || listening) ? 1 + 0.06 * sin(time * (listening ? 6 : 3)) : 1
            ZStack {
                Circle().fill(theme.angular).rotationEffect(.degrees(active ? time * 90 : 0)).blur(radius: 0.5)
                Image(systemName: state.symbol).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            }
            .accessibilityLabel(state.label)
            .scaleEffect(theme.reduceMotion ? 1 : pulse)
            .shadow(color: theme.primary.opacity(active ? 0.7 : 0.3), radius: active ? 8 : 4)
        }
    }
}

struct MicButton: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Button { model.toggleListening() } label: {
            Image(systemName: model.voice.listening ? "mic.fill" : "mic")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(model.voice.listening ? .white : .secondary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(model.voice.listening ? AnyShapeStyle(model.theme.gradient) : AnyShapeStyle(Color.primary.opacity(0.07))))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.voice.listening ? "End listening" : "Start voice command")
        .disabled(!model.settings.voice.enabled)
        .help("Voice (\(HotkeyCenter.Hotkey(model.settings.hotkeys.pushToTalk)?.description ?? ""))")
    }
}

struct StopButton: View {
    @Environment(AppModel.self) private var model
    @State private var hover = false
    var body: some View {
        Button { model.stop() } label: {
            HStack(spacing: 5) {
                Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold))
                Text("Stop").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 30)
            .background(Capsule().fill(Theme.danger.opacity(hover ? 1 : 0.88)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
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
            Chip(icon: model.mode.icon, text: model.mode.title, tint: model.theme.primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.isRunning)
        .help(model.mode.explanation)
    }
}

struct ActivityList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(model.activity) { item in
                        ActivityRow(item: item, showReasoning: model.settings.appearance.showReasoning)
                            .id(item.id)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .scrollIndicators(.never)
            .onChange(of: model.activity.count) { _, _ in
                if let last = model.activity.last { withAnimation(model.theme.spring()) { proxy.scrollTo(last.id, anchor: .bottom) } }
            }
        }
    }
}

struct ActivityRow: View {
    var item: ActivityItem
    var showReasoning: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(tint.opacity(0.14)).frame(width: 24, height: 24)
                if item.status == .running {
                    Circle().trim(from: 0, to: 0.7).stroke(theme.gradient, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 24, height: 24).rotationEffect(.degrees(0)).modifier(Spin(active: !theme.reduceMotion))
                }
                Image(systemName: statusIcon).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
                    .contentTransition(.symbolEffect(.replace))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13, weight: item.kind == .user || item.kind == .done ? .semibold : .regular))
                    .foregroundStyle(item.status == .blocked ? .secondary : .primary)
                    .shimmer(item.status == .running && item.kind == .thinking)
                    .lineLimit(item.kind == .done || item.kind == .user ? 4 : 2)
                if let d = item.detail, showReasoning || item.status != .ok {
                    Text(d).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 6)
            if let l = item.latencyMs {
                Text(l < 1 ? "<1 ms" : (l < 1000 ? "\(Int(l)) ms" : String(format: "%.1f s", l / 1000)))
                    .font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(item.kind == .user ? Color.primary.opacity(0.05) : .clear))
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
        case .ok: return item.kind == .thinking ? theme.secondary : Theme.success
        case .failed: return Theme.danger
        case .blocked: return Theme.warning
        case .running: return theme.primary
        case .neutral:
            switch item.kind {
            case .warning: return Theme.warning
            case .error: return Theme.danger
            case .route: return theme.secondary
            default: return .secondary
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

struct ConfirmationCard: View {
    var pending: PendingConfirmation
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        let r = pending.request
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill").font(.system(size: 16)).foregroundStyle(Theme.warning)
                Text("Allow this action?").font(.system(size: 14, weight: .semibold))
                Chip(text: "\(r.risk) risk".capitalized, tint: r.risk >= .high ? Theme.danger : Theme.warning)
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    let left = max(0, Int(r.timeoutSeconds - t.date.timeIntervalSince(pending.started)))
                    ZStack {
                        Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 2.5)
                        Circle().trim(from: 0, to: CGFloat(left) / CGFloat(max(1, r.timeoutSeconds)))
                            .stroke(Theme.warning, style: StrokeStyle(lineWidth: 2.5, lineCap: .round)).rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 1), value: left)
                        Text("\(left)").font(.system(size: 9, weight: .semibold, design: .rounded)).foregroundStyle(.secondary)
                    }.frame(width: 24, height: 24)
                }
            }
            Text(r.summary).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if !r.reasons.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(r.reasons, id: \.self) { reason in
                        Label(reason, systemImage: "smallcircle.filled.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text("Timeout denies.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Deny") { model.resolveConfirmation(false) }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                Button("Allow once") { model.resolveConfirmation(true) }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .controlSize(.large)
                    .tint(r.risk >= .high ? Theme.danger : theme.primary)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.warning.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.warning.opacity(0.4), lineWidth: 1))
    }
}

struct PausedBanner: View {
    var reason: String
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "pause.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text("You have control").font(.system(size: 13, weight: .semibold))
                Text("\(reason). OpenDive never resumes on its own.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Stop") { model.stop() }.controlSize(.regular)
            Button("Resume") { model.resume() }.buttonStyle(.borderedProminent).controlSize(.regular)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

struct SummaryCard: View {
    var summary: TaskSummaryInfo
    @Environment(\.theme) private var theme
    var body: some View {
        HStack(spacing: 8) {
            Chip(icon: "clock", text: summary.durationMs < 1000 ? "\(Int(summary.durationMs)) ms" : String(format: "%.1f s", summary.durationMs / 1000))
            Chip(icon: "cursorarrow.click", text: "\(summary.actions) action\(summary.actions == 1 ? "" : "s")")
            Chip(icon: "sparkles", text: "\(summary.modelCalls) model call\(summary.modelCalls == 1 ? "" : "s")")
            Chip(icon: "dollarsign.circle", text: summary.costKnown ? String(format: "$%.4f", summary.costUSD) : "cost unknown")
            Chip(icon: "point.3.connected.trianglepath.dotted", text: summary.architecture.title, tint: theme.secondary)
            Spacer()
        }
    }
}

struct NotesView: View {
    var notes: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(notes, id: \.self) { n in
                Label(n, systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IdleSuggestions: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            let items = model.target == .sandbox ? ScenarioSuite.practiceExamples : Array(model.history.prefix(5))
            if !items.isEmpty {
                Text(model.target == .sandbox ? "Try in the practice desktop" : "Recent")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                FlowLayout(spacing: 6) {
                    ForEach(items, id: \.self) { s in
                        Button { model.input = s; model.submit() } label: {
                            Text(s).font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Capsule().fill(Color.primary.opacity(0.06)))
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !model.suiteIssues.isEmpty {
                ForEach(model.suiteIssues.prefix(3), id: \.self) { i in
                    Label(i, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 4)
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
                Label("Sandbox", systemImage: "square.dashed").tag(ControlTarget.sandbox)
                Label("Live", systemImage: "macwindow").tag(ControlTarget.live)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 170)
            .disabled(model.isRunning)
            .help("Sandbox: a practice desktop with synthetic data. Live: your real Mac.")
            if model.target == .sandbox {
                Button { openWindow(id: "sandbox") } label: { Image(systemName: "rectangle.on.rectangle") }
                    .buttonStyle(.borderless).help("Show the practice desktop")
            }
            if let r = model.routeLabel { Chip(icon: "arrow.triangle.branch", text: r, tint: model.theme.secondary) }
            if model.settings.appearance.showLatencyChips {
                if let p = model.perceptionMs { Chip(icon: "eye", text: "\(Int(p)) ms") }
                if let m = model.lastModelMs { Chip(icon: "sparkles", text: m < 1000 ? "\(Int(m)) ms" : String(format: "%.1f s", m / 1000)) }
            }
            if model.settings.privacy.localOnly { Chip(icon: "lock.fill", text: "Local only", tint: Theme.success) }
            Spacer()
            if model.taskCost > 0 { Text(String(format: "$%.4f", model.taskCost)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            Button { openWindow(id: "inspector") } label: { Image(systemName: "waveform.path.ecg") }
                .buttonStyle(.borderless).help("Research inspector")
            Button { openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless).help("Settings")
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

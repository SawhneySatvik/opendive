import SwiftUI
import OpenDiveCore
import OpenDiveMac

struct MenuBarIcon: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: model.voice.listening ? CompanionState.listening.symbol : model.companion.symbol)
            .accessibilityLabel("OpenDive, \(model.companion.label)")
            .symbolEffect(.pulse, isActive: !model.theme.reduceMotion && (model.isRunning || model.voice.listening))
            .task {
                guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) else { return }
                HotkeyBinder.apply(model)
                model.applyAppearance()
                if !model.settings.onboardingComplete {
                    openWindow(id: "welcome")
                    NSApp.activate()
                }
            }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @FocusState private var asking: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AgentOrb(active: model.isRunning, listening: model.voice.listening, state: model.companion).frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("OpenDive").font(.system(size: 16, weight: .semibold, design: .rounded))
                    Text(model.companion.label).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.settings.privacy.localOnly { Chip(icon: "lock.fill", text: "Local only", tint: Theme.success) }
                Button { PanelController.shared.show() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.borderless).accessibilityLabel("Open command bar")
            }
            HStack(spacing: 7) {
                TextField(model.isRunning ? "Answer or correct…" : "Ask OpenDive…", text: $model.input)
                    .textFieldStyle(.plain).focused($asking).onSubmit { model.submit() }
                    .accessibilityLabel("Instruction")
                MicButton()
                Button { model.submit() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }.buttonStyle(.plain).foregroundStyle(model.theme.primary)
                    .disabled(model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Submit instruction")
            }
            .disabled(model.confirmation != nil || model.preview != nil)
            .padding(.horizontal, 10).frame(height: 44)
            .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            if let end = model.voice.deadline {
                ListeningIndicator(deadline: end)
            } else if model.settings.voice.enabled && !model.voice.listening && model.confirmation == nil && model.preview == nil {
                Button { model.startListening(handsFree: true) } label: {
                    Label("Start hands-free · \(model.settings.voice.handsFreeSeconds)s", systemImage: "waveform")
                }.buttonStyle(.borderless).font(.callout)
            }
            if let error = model.previewError ?? model.voice.error { Text(error).foregroundStyle(.red).font(.caption) }
            if let plan = model.preview { PreviewCard(plan: plan) }
            if let pending = model.confirmation { ConfirmationCard(pending: pending) }
            if !model.annotations.isEmpty {
                Button("Clear guidance") { model.clearAnnotations(); OverlayController.shared.hideIfIdle() }
            }
            if model.isRunning { liveTask }
            else if model.preview == nil, let summary = model.summary { lastTask(summary) }
            else if !model.notes.isEmpty { Text(model.notes.last ?? "").font(.caption).foregroundStyle(.secondary) }
            if model.confirmation == nil && model.preview == nil {
                modes
                models
            }
            Divider()
            HStack(spacing: 15) {
                Button { openWindow(id: "sandbox"); NSApp.activate() } label: { Label("Practice", systemImage: "square.dashed") }
                Button { inspect() } label: { Label("Inspector", systemImage: "waveform.path.ecg") }
                Menu {
                    ForEach(model.history, id: \.self) { text in
                        Button(String(text.prefix(70))) { model.input = text; asking = true }
                    }
                    Divider()
                    Button("Clear recents") { model.clearHistory() }
                } label: { Image(systemName: "clock.arrow.circlepath") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Recent instructions")
                    .disabled(model.isRunning || model.history.isEmpty)
                Spacer()
                Button { openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }.accessibilityLabel("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.accessibilityLabel("Quit OpenDive")
            }.buttonStyle(.borderless).font(.callout)
        }
        .padding(16).frame(width: 392)
        .background(.background)
        .environment(\.theme, model.theme).tint(model.theme.primary)
        .onAppear { asking = model.confirmation == nil && model.preview == nil }
    }

    private func inspect() { openWindow(id: "inspector"); NSApp.activate() }

    private var modes: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Target", selection: $model.target) {
                Text("Practice desktop").tag(ControlTarget.sandbox)
                Text("This Mac").tag(ControlTarget.live)
            }.pickerStyle(.segmented).labelsHidden()
            if model.target == .live && !model.runtime.missingLivePermissions(mode: model.mode).isEmpty {
                Button("Review live permissions") { openSettings(); NSApp.activate() }.buttonStyle(.link)
            }
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 6) {
                ForEach(InteractionMode.allCases, id: \.self) { mode in
                    let selected = mode == model.mode
                    Button { model.mode = mode } label: {
                        HStack {
                            Label(mode.title, systemImage: mode.icon)
                            Spacer()
                            if selected { Image(systemName: "checkmark") }
                        }.font(.callout.weight(.medium)).padding(.horizontal, 10).frame(height: 31)
                        .background(selected ? model.theme.primary.opacity(0.18) : Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(model.mode.explanation).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.disabled(model.isRunning || model.voice.listening)
    }

    private var liveTask: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.instruction).lineLimit(2).fontWeight(.medium)
                Spacer()
                Text(model.startedAt, style: .timer).font(.caption).monospacedDigit()
            }
            HStack {
                ForEach(["Look", "Decide", "Act", "Check"], id: \.self) { name in
                    let active = name == stage
                    Text(name).font(.caption.bold()).frame(maxWidth: .infinity)
                        .padding(.vertical, 5).background(active ? model.theme.primary.opacity(0.22) : Color.clear, in: Capsule())
                        .accessibilityValue(active ? "Current" : "")
                }
            }
            Text(model.modelLabel ?? model.routeLabel ?? model.settings.execution.architecture.title).font(.caption).foregroundStyle(.secondary)
            ForEach(model.activity.filter { $0.kind == .action }.suffix(2)) { item in
                Label(item.title, systemImage: item.icon).lineLimit(1).font(.caption)
            }
            if model.phase == .waiting && model.confirmation == nil { Text(model.streamingMessage ?? "Waiting for your answer").font(.callout) }
            HStack {
                if model.confirmation == nil {
                    if model.pausedReason != nil { Button("Resume") { model.resume() } }
                    else { Button("Pause") { model.runtime.pause() } }
                }
                Spacer()
                Button("Stop") { model.stop() }.buttonStyle(.borderedProminent).tint(Theme.danger).keyboardShortcut(".", modifiers: .command)
            }
        }.padding(11).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var stage: String {
        switch model.phase {
        case .observing: "Look"
        case .executing: "Act"
        case .verifying: "Check"
        default: "Decide"
        }
    }

    private func lastTask(_ s: TaskSummaryInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.instruction).fontWeight(.medium).lineLimit(2)
            Text(s.text).lineLimit(2).font(.callout)
            let cost = s.costKnown ? String(format: "$%.4f", s.costUSD) : "Cost unknown"
            Text("\(s.durationMs / 1000, specifier: "%.1f")s · \(s.actions) actions · \(s.modelCalls) calls · \(cost)")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            HStack {
                Button("Run again") { model.start(model.instruction) }
                Button("Inspect") { inspect() }
            }
        }.padding(11).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var models: some View {
        let today = model.isRunning ? model.spend.dayUSD + model.taskCost : model.spend.dayUSD
        let limit = model.settings.budget.dailyUSD
        return VStack(spacing: 6) {
            HStack {
                Text("Models").fontWeight(.semibold)
                Spacer()
                Text("Frames \(model.framesSent) sent · \(model.framesSkipped) skipped").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(ModelRole.allCases) { role in
                HStack {
                    Text(role.title).font(.callout)
                    Spacer()
                    Menu {
                        Button("Unassigned") { model.settings.roles[role] = nil }
                        ForEach(model.settings.providers.filter { $0.enabled && $0.connectionIssue(model.settings.privacy, images: role == .localVision || role == .computerUse) == nil }) { e in
                            ForEach(e.models.filter { CapabilityNegotiation.eligible(e, $0, for: role) }, id: \.self) { id in
                                Button("\(e.name) · \(id)") { model.settings.roles[role] = ModelRef(provider: e.id, model: id) }
                            }
                        }
                        Divider()
                        Button("Configure models…") { openSettings(); NSApp.activate() }
                    } label: { Text(readiness(role)).lineLimit(1) }
                    .menuStyle(.borderlessButton).frame(maxWidth: 205).accessibilityLabel("Switch \(role.title) model")
                    .disabled(model.isRunning)
                }
            }
            ProgressView(value: min(today, max(0, limit)), total: max(0.001, limit))
                .accessibilityLabel("Daily spend").padding(.top, 3)
            HStack {
                Text(String(format: "$%.2f of $%.2f today", today, limit))
                Spacer()
                Text(model.settings.execution.architecture.title)
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private func readiness(_ role: ModelRole) -> String {
        guard let ref = model.settings.roles[role] else { return "Unassigned" }
        guard let e = model.settings.provider(ref.provider), e.enabled else { return "Disabled" }
        if e.connectionIssue(model.settings.privacy, images: role == .localVision || role == .computerUse) != nil { return "Blocked" }
        let status = model.providerStatus[e.id]
        if e.needsKey && status?.hasKey != true { return "Add key · \(e.name)" }
        if status?.reachable == false { return "Unavailable · \(e.name)" }
        if !CapabilityNegotiation.eligible(e, ref.model, for: role) { return "Incompatible" }
        if e.isLocal && e.kind != .appleOnDevice && status?.discovered.contains(where: { $0.id == ref.model }) != true {
            return "Unverified · \(ref.model)"
        }
        return "\(e.isLocal ? "Ready" : "Configured") · \(ref.model)"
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
                if page > 0 { Button("Back") { withAnimation(theme.spring()) { page -= 1 } } }
                Button(page == 3 ? "Start" : "Continue") {
                    if page == 3 { finish() } else { withAnimation(theme.spring()) { page += 1 } }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 620, height: 500)
        .background(VisualEffect(material: .sidebar, blending: .behindWindow))
        .environment(\.theme, theme)
        .tint(theme.primary)
        .animation(theme.spring(), value: page)
    }

    var welcome: some View {
        VStack(spacing: 18) {
            AgentOrb(active: true, listening: false).frame(width: 84, height: 84)
            Text("Meet OpenDive").font(.system(size: 30, weight: .semibold, design: .rounded))
            Text("Tell your Mac what to do — by voice or text — and watch it happen.").font(.system(size: 15)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                principle("hand.raised.fill", "You stay in control", "Move the mouse or press ⎋⎋ and it stops instantly. It never resumes on its own.")
                principle("cpu", "Any model, even fully local", "Claude, OpenAI, Ollama, LM Studio or Apple's on-device model — your choice.")
                principle("checkmark.shield.fill", "Careful by default", "Starts in a practice desktop. Sending, deleting, buying and security changes always ask first.")
            }
            .padding(.top, 8)
        }
    }

    func principle(_ icon: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 18)).foregroundStyle(model.theme.gradient).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(body).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 460, alignment: .leading)
    }

    var models: some View {
        @Bindable var model = model
        let ollama = model.providerStatus["ollama"] ?? ProviderStatus()
        return VStack(alignment: .leading, spacing: 16) {
            Text("Choose your models").font(.system(size: 22, weight: .semibold, design: .rounded))
            HStack(alignment: .top, spacing: 14) {
                card(icon: "desktopcomputer", title: "On this Mac", lines: [
                    "Ollama: " + (ollama.reachable == true ? "\(ollama.discovered.count) model(s)" : "not running"),
                    "Apple on-device: " + (model.appleModel.available ? "ready" : model.appleModel.reason),
                ], footer: "Private and free. Small models handle simple, accessible apps well.")
                card(icon: "cloud", title: "Cloud", lines: [
                    "Claude, OpenAI, Gemini, OpenRouter",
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
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    var permissions: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Permissions (optional)").font(.system(size: 22, weight: .semibold, design: .rounded))
            Text("The practice desktop needs none. To let OpenDive act on your Mac, grant these when you're ready — macOS asks only when you click.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            PermissionsPane().frame(height: 300)
        }
    }

    var ready: some View {
        VStack(spacing: 16) {
            Image(systemName: "command").font(.system(size: 44)).foregroundStyle(model.theme.gradient)
            Text("You're set").font(.system(size: 26, weight: .semibold, design: .rounded))
            Text("Press \(HotkeyCenter.Hotkey(model.settings.hotkeys.summon)?.description ?? "⌥Space") anywhere to open the command bar. Hold \(HotkeyCenter.Hotkey(model.settings.hotkeys.pushToTalk)?.description ?? "") to talk.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Text("Try: “Turn on Dark Mode in System Settings” in the practice desktop.").font(.system(size: 13))
        }
    }

    func finish() {
        model.settings.onboardingComplete = true
        dismissWindow(id: "welcome")
        openWindow(id: "sandbox")
        PanelController.shared.show()
    }
}

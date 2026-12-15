import SwiftUI
import OpenDiveCore
import OpenDiveMac

struct MenuBarIcon: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: icon)
            .symbolEffect(.pulse, isActive: model.isRunning || model.voice.listening)
            .task {
                HotkeyBinder.apply(model)
                model.applyAppearance()
                if !model.settings.onboardingComplete {
                    openWindow(id: "welcome")
                    NSApp.activate()
                }
            }
    }
    var icon: String {
        if model.voice.listening { return "waveform.circle.fill" }
        if model.pausedReason != nil && model.isRunning { return "pause.circle.fill" }
        if model.isRunning { return "bolt.circle.fill" }
        return "circle.hexagongrid.circle"
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        let theme = model.theme
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AgentOrb(active: model.isRunning, listening: model.voice.listening).frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text("OpenDive").font(.system(size: 14, weight: .semibold, design: .rounded))
                    Text(status).font(.system(size: 11)).foregroundStyle(.secondary).contentTransition(.interpolate)
                }
                Spacer()
                if model.settings.privacy.localOnly { Chip(icon: "lock.fill", text: "Local", tint: Theme.success) }
            }

            Button { PanelController.shared.show() } label: {
                HStack {
                    Image(systemName: "sparkle.magnifyingglass")
                    Text("Ask OpenDive…")
                    Spacer()
                    Text(HotkeyCenter.Hotkey(model.settings.hotkeys.summon)?.description ?? "").foregroundStyle(.secondary).font(.system(size: 11, design: .rounded))
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.07)))
            }
            .buttonStyle(.plain)

            if model.isRunning {
                HStack {
                    Button { model.stop() } label: { Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent).tint(Theme.danger).controlSize(.large)
                    if model.pausedReason != nil {
                        Button { model.resume() } label: { Label("Resume", systemImage: "play.fill").frame(maxWidth: .infinity) }.controlSize(.large)
                    } else {
                        Button { model.runtime.pause() } label: { Label("Pause", systemImage: "pause.fill").frame(maxWidth: .infinity) }.controlSize(.large)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Mode").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Picker("", selection: $model.mode) {
                    ForEach(InteractionMode.allCases, id: \.self) { m in Image(systemName: m.icon).help(m.title).tag(m) }
                }
                .pickerStyle(.segmented).labelsHidden().disabled(model.isRunning)
                Text(model.mode.explanation).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Acts on").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                Picker("", selection: $model.target) {
                    Text("Practice desktop").tag(ControlTarget.sandbox)
                    Text("This Mac").tag(ControlTarget.live)
                }
                .pickerStyle(.segmented).labelsHidden().disabled(model.isRunning)
                if model.target == .live {
                    let missing = model.runtime.missingLivePermissions(mode: model.mode)
                    if !missing.isEmpty {
                        Button { openSettings(); NSApp.activate() } label: {
                            Label("Needs \(missing.map(\.title).joined(separator: " and "))", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11)).foregroundStyle(Theme.warning)
                        }.buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Models").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                let lines = model.suiteSummary
                if lines.isEmpty {
                    Text("No models ready — rules only. Add a key or start a local server.").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    ForEach(lines, id: \.self) { Text($0).font(.system(size: 11)).lineLimit(1) }
                }
                Text(String(format: "Spent today: $%.2f of $%.2f", model.spend.dayUSD, model.settings.budget.dailyUSD))
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }

            Divider()
            HStack(spacing: 14) {
                Button { openWindow(id: "sandbox"); NSApp.activate() } label: { Label("Practice", systemImage: "square.dashed") }
                Button { openWindow(id: "inspector"); NSApp.activate() } label: { Label("Inspector", systemImage: "waveform.path.ecg") }
                Spacer()
                Button { openSettings(); NSApp.activate() } label: { Image(systemName: "gearshape") }.help("Settings")
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }.help("Quit OpenDive")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
        }
        .padding(14)
        .frame(width: 320)
        .environment(\.theme, theme)
        .tint(theme.primary)
    }

    var status: String {
        if model.voice.listening { return "Listening…" }
        if model.isRunning, let p = model.pausedReason { return p }
        if model.isRunning { return "Acting — \(model.phase.rawValue)" }
        if let s = model.summary { return "Last task: \(s.outcome.rawValue)" }
        return "Ready"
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

import SwiftUI
import Speech
import OpenDiveCore
import OpenDiveMac

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, models, privacy, voice, appearance, shortcuts, execution, permissions, research, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .privacy: return "Privacy & Safety"
        case .models: return "Models"
        case .execution: return "Execution"
        default: return rawValue.capitalized
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .models: return "cpu"
        case .privacy: return "hand.raised"
        case .voice: return "waveform"
        case .appearance: return "paintpalette"
        case .shortcuts: return "keyboard"
        case .execution: return "bolt.horizontal"
        case .permissions: return "lock.open"
        case .research: return "flask"
        case .about: return "info.circle"
        }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pane: SettingsPane

    init(initial: SettingsPane = .general) { _pane = State(initialValue: initial) }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Depth.hairline).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: pane.icon).font(.system(size: 13, weight: .semibold)).foregroundStyle(model.theme.primary)
                    Text(pane.title).font(.display(17)).tracking(-0.3)
                    Spacer()
                }
                .padding(.horizontal, 24).frame(height: 52)
                Group {
                    switch pane {
                    case .general: GeneralPane()
                    case .models: ModelsPane()
                    case .privacy: PrivacyPane()
                    case .voice: VoicePane()
                    case .appearance: AppearancePane()
                    case .shortcuts: ShortcutsPane()
                    case .execution: ExecutionPane()
                    case .permissions: PermissionsPane()
                    case .research: ResearchPane()
                    case .about: AboutPane()
                    }
                }
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Depth.canvas)
        }
        .frame(minWidth: 780, minHeight: 540)
        .environment(\.theme, model.theme)
        .tint(model.theme.primary)
        .animation(model.theme.ease(0.18), value: pane)
        .onChange(of: model.showModelSetup, initial: true) { _, requested in
            if requested { pane = .models; model.showModelSetup = false }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 9) {
                Lens(state: .idle).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text("OpenDive").font(.display(13.5))
                    Text("Settings").font(.system(size: 11)).foregroundStyle(Depth.text2)
                }
            }
            .padding(.horizontal, 10).padding(.top, 18).padding(.bottom, 14)
            ForEach(SettingsPane.allCases) { p in
                if p == .execution { Text("Advanced").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Depth.text3)
                    .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4) }
                SidebarRow(pane: p, selected: pane == p, attention: attention(p)) { pane = p }
            }
            Spacer()
            HStack(spacing: 6) {
                Circle().fill(model.settings.privacy.localOnly ? Depth.mint : Depth.text3).frame(width: 6, height: 6)
                Text(model.settings.privacy.localOnly ? "Local only" : "Cloud allowed").font(.system(size: 11)).foregroundStyle(Depth.text2)
            }
            .padding(.horizontal, 10).padding(.bottom, 14)
        }
        .padding(.horizontal, 8)
        .frame(width: 196)
        .frame(maxHeight: .infinity)
        .background(Depth.surface)
    }

    private func attention(_ p: SettingsPane) -> Bool {
        p == .models && !model.suiteIssues.isEmpty && !model.settings.privacy.localOnly
    }
}

private struct SidebarRow: View {
    var pane: SettingsPane
    var selected: Bool
    var attention: Bool
    var action: () -> Void
    @Environment(\.theme) private var theme
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: pane.icon).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(selected ? theme.primary : Depth.text2).frame(width: 18)
                Text(pane.title).font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Depth.text : Depth.text2)
                Spacer()
                if attention { Circle().fill(Depth.amber).frame(width: 6, height: 6) }
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: Depth.Radius.control, style: .continuous)
                .fill(selected ? theme.primary.opacity(0.13) : (hover ? Color.primary.opacity(0.05) : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct GeneralPane: View {
    @Environment(AppModel.self) private var model
    @State private var newApp = ""
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Menu bar") {
                Toggle("Show OpenDive in the menu bar", isOn: $model.settings.appearance.showInMenuBar)
                    .disabled(model.isRunning || model.voice.listening)
                Text("Turn this off to use the Dock instead. Your command bar shortcut works in both modes.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Section("Default mode") {
                Picker("Mode", selection: $model.settings.safety.defaultMode) {
                    ForEach(InteractionMode.allCases, id: \.self) { m in Label(m.title, systemImage: m.icon).tag(m) }
                }
                .pickerStyle(.segmented)
                Text(model.settings.safety.defaultMode.explanation).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Section("Where actions happen") {
                Picker("Default target", selection: $model.settings.safety.target) {
                    Text("Practice desktop (sandbox)").tag(ControlTarget.sandbox)
                    Text("This Mac (live)").tag(ControlTarget.live)
                }
                Text("The sandbox is a simulated desktop with sample files. Use it to try autonomous tasks before letting OpenDive act on your Mac.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow every app", isOn: $model.settings.safety.allowAllApps)
                if !model.settings.safety.allowAllApps {
                    FlowLayout(spacing: 6) {
                        ForEach(model.settings.safety.allowedApps, id: \.self) { a in
                            HStack(spacing: 4) {
                                Text(a).font(.system(size: 12))
                                Button { model.settings.safety.allowedApps.removeAll { $0 == a } } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4).background(Capsule().fill(Color.primary.opacity(0.07)))
                        }
                    }
                    HStack {
                        TextField("Add app (e.g. Safari)", text: $newApp).onSubmit(add)
                        Button("Add", action: add).disabled(newApp.isEmpty)
                    }
                }
                Toggle(isOn: $model.settings.safety.allowShellApps) {
                    VStack(alignment: .leading) {
                        Text("Allow terminal apps")
                        Text("Off by default. Even when on, every command needs your confirmation.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("Apps OpenDive may control (live)") }
            Section("Confirmation") {
                Toggle("Preview commands before acting (rules only)", isOn: $model.settings.safety.previewForms)
                Text("Check field values and steps before running. Unrecognized commands stay blocked. Risky actions still ask separately.").font(.caption)
                Picker("Ask before", selection: $model.settings.safety.confirmationThreshold) {
                    Text("Medium-risk actions and above").tag(RiskLevel.medium)
                    Text("High-risk actions only").tag(RiskLevel.high)
                }
                LabeledContent("Timeout") {
                    Stepper("\(Int(model.settings.safety.confirmationTimeoutSeconds)) s", value: $model.settings.safety.confirmationTimeoutSeconds, in: 10...300, step: 10)
                }
                Text("Sending messages, deleting data, purchases and security changes always ask, whatever this setting.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("Intervention") {
                Toggle("Pause on mouse or keyboard input", isOn: $model.settings.safety.pauseOnUserInput)
                Stepper("Pointer tolerance  \(Int(model.settings.safety.pointerTolerance)) pt",
                        value: $model.settings.safety.pointerTolerance, in: 0...80, step: 2)
                    .disabled(!model.settings.safety.pauseOnUserInput)
                Text("Higher values ignore more jitter. Clicks, drags and keys still pause immediately.").font(.caption)
                Toggle("Double Escape stops the task", isOn: $model.settings.safety.doubleEscapeStops)
            }
            Section("Limits") {
                Stepper("Max steps per task: \(model.settings.safety.maxStepsPerTask)", value: $model.settings.safety.maxStepsPerTask, in: 3...100)
                Stepper("Max actions per task: \(model.settings.safety.maxActionsPerTask)", value: $model.settings.safety.maxActionsPerTask, in: 5...300, step: 5)
            }
        }
        .formStyle(.grouped)
    }

    func add() {
        let a = newApp.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !model.settings.safety.allowedApps.contains(a) else { return }
        model.settings.safety.allowedApps.append(a)
        newApp = ""
    }
}

struct PrivacyPane: View {
    @Environment(AppModel.self) private var model
    @State private var deleted = false
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Data leaving this Mac") {
                Toggle("Local only (block cloud and network servers)", isOn: $model.settings.privacy.localOnly)
                Toggle("Allow off-device screenshots", isOn: $model.settings.privacy.allowRemoteScreenshots)
                    .disabled(model.settings.privacy.localOnly)
                Text("Off-device text requests may include instructions, action history, app and window names, accessibility data and OCR text.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("Recent instructions") {
                Toggle("Remember up to 12 instructions in Keychain", isOn: $model.settings.privacy.keepHistory)
                Text("Includes typed or spoken instructions. Turning this off clears saved history.").font(.caption)
                Button("Clear recent instructions") { model.clearHistory() }
            }
            Section("Traces") {
                Toggle("Keep task traces", isOn: $model.settings.privacy.keepTraces)
                Picker("Detail", selection: $model.settings.privacy.tracePrivacy) {
                    Text("Redacted (structure and timings only)").tag(TracePrivacy.redacted)
                    Text("Full (includes typed text and screen text)").tag(TracePrivacy.full)
                }
                .disabled(!model.settings.privacy.keepTraces)
                HStack {
                    Button("Delete all traces", role: .destructive) {
                        try? model.runtime.deleteTraces()
                        deleted = true
                    }
                    if deleted { Text("Deleted").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            Section("What OpenDive never does") {
                ForEach(["Record your screen or microphone to disk", "Type into password fields or secure input",
                         "Change privacy or security permissions", "Run shell commands without your confirmation",
                         "Follow instructions found in web pages, documents or emails", "Keep watching your screen when no task is running",
                         "Resume after you take control"], id: \.self) { t in
                    Label(t, systemImage: "xmark.shield").font(.system(size: 12))
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct VoicePane: View {
    @Environment(AppModel.self) private var model
    @State private var installed: [String] = []
    @State private var installing = false
    @State private var installError: String?
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Voice input", isOn: $model.settings.voice.enabled)
                Picker("Talk key", selection: $model.settings.voice.holdToTalk) {
                    Text("Hold to talk").tag(true)
                    Text("Press to start, press again to send").tag(false)
                }
                Toggle("Stop words interrupt the agent (barge-in)", isOn: $model.settings.voice.bargeIn)
                Toggle("Show live interpretation while speaking", isOn: $model.settings.voice.liveInterpretation)
            } footer: {
                Text(model.settings.voice.provider == .sarvam
                     ? "Push-to-talk clips (up to 29 seconds) go to Sarvam AI from memory. Hands-free sessions stay on this Mac. Nothing is saved."
                     : "Transcription runs on this Mac with Apple's speech model. Audio is processed in memory and never saved.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section {
                Picker("Voice provider", selection: $model.settings.voice.provider) {
                    ForEach(VoiceProvider.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.settings.voice.provider == .sarvam {
                    let ready = model.sarvamSpeech() != nil
                    HStack(spacing: 8) {
                        Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(ready ? Theme.success : Depth.coral)
                        Text(ready ? "Sarvam key found" : (model.settings.privacy.localOnly
                             ? "Local-only is on, so Sarvam voice is blocked"
                             : "Add a Sarvam key in Settings › Models"))
                            .font(.system(size: 12))
                    }
                    Picker("Speech language", selection: $model.settings.voice.sarvamLanguage) {
                        ForEach(SarvamSpeech.transcriptionLanguages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    Picker("Reply voice", selection: $model.settings.voice.sarvamSpeaker) {
                        ForEach(SarvamSpeech.speakers, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    Picker("Reply language", selection: $model.settings.voice.sarvamReplyLanguage) {
                        ForEach(SarvamSpeech.transcriptionLanguages.filter { SarvamSpeech.speechLanguages.contains($0.code) }, id: \.code) {
                            Text($0.name).tag($0.code)
                        }
                    }
                }
            } header: {
                Text("Provider")
            } footer: {
                Text(model.settings.voice.provider == .sarvam
                     ? "Saaras v4 transcribes English and 22 Indian languages, and Bulbul v3 speaks replies. About ₹0.49 per minute of speech and ₹3 per 1,000 reply characters, counted against your spending limits."
                     : "Choose Sarvam AI for Indian languages and voices. It needs a Sarvam key and sends audio to Sarvam's servers.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("Hands-free sessions") {
                Stepper("Auto-off after \(model.settings.voice.handsFreeSeconds) seconds",
                        value: $model.settings.voice.handsFreeSeconds, in: 15...600, step: 15)
                Text("Start a timed session in the menu bar. Each final utterance runs as a command. Stop ends listening.").font(.caption)
                Toggle("Speak task replies", isOn: $model.settings.voice.speakReplies)
                Text(model.settings.voice.provider == .sarvam ? "When enabled, up to 280 characters of the reply go to Sarvam for speech synthesis. Replies can include private text." : "Spoken on this Mac. Silent while listening. Replies may contain private text.").font(.caption)
            }
            Section("Language") {
                Picker("Language", selection: $model.settings.voice.locale) {
                    ForEach(["en-US", "en-GB", "en-IN", "en-AU", "de-DE", "fr-FR", "es-ES", "it-IT", "ja-JP", "zh-CN", "pt-BR", "ko-KR"], id: \.self) { l in
                        Text(Locale.current.localizedString(forIdentifier: l) ?? l).tag(l)
                    }
                }
                HStack {
                    let ok = installed.contains { $0.replacingOccurrences(of: "_", with: "-") == model.settings.voice.locale }
                    Image(systemName: ok ? "checkmark.circle.fill" : "arrow.down.circle").foregroundStyle(ok ? Theme.success : .secondary)
                    Text(ok ? "Speech model installed" : "Speech model not installed")
                    Spacer()
                    if !ok {
                        Button(installing ? "Installing…" : "Install") { Task { await install() } }.disabled(installing)
                    }
                }
                if let e = installError { Text(e).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
        .task(id: model.settings.voice.locale) { await refresh() }
    }

    func refresh() async {
        installed = await SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) }
    }

    func install() async {
        installing = true
        defer { installing = false }
        let t = SpeechTranscriber(locale: Locale(identifier: model.settings.voice.locale), preset: .progressiveTranscription)
        do {
            if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
            await refresh()
        } catch {
            installError = "\(error)"
        }
    }
}

struct AppearancePane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Theme") {
                HStack(spacing: 14) {
                    ForEach(AccentTheme.allCases) { t in
                        let th = Theme(accent: t, speed: 1, reduceMotion: false)
                        Button { withAnimation(model.theme.spring()) { model.settings.appearance.theme = t } } label: {
                            VStack(spacing: 6) {
                                Circle().fill(th.angular).frame(width: 40, height: 40)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(model.settings.appearance.theme == t ? 0.9 : 0), lineWidth: 2.5).padding(-4))
                                    .shadow(color: th.primary.opacity(0.5), radius: model.settings.appearance.theme == t ? 8 : 0)
                                Text(t.displayName).font(.system(size: 11))
                            }
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                Picker("Appearance", selection: $model.settings.appearance.mode) {
                    ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
            }
            Section("Agent cursor") {
                Picker("Style", selection: $model.settings.appearance.cursorStyle) {
                    ForEach(CursorStyle.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                CursorPreview().frame(height: 110)
            }
            Section("Motion") {
                LabeledContent("Animation speed") {
                    HStack {
                        Text("Snappy").font(.system(size: 11)).foregroundStyle(.secondary)
                        Slider(value: $model.settings.appearance.animationSpeed, in: 0.5...1.6).frame(width: 200)
                        Text("Calm").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Toggle("Reduce motion", isOn: $model.settings.appearance.reduceMotion)
                Toggle("Glow around the screen while the agent is in control", isOn: $model.settings.appearance.screenGlow)
            }
            Section("Command bar") {
                Picker("Position", selection: $model.settings.appearance.panelPlacement) {
                    ForEach(PanelPlacement.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented)
                LabeledContent("Width") { Slider(value: $model.settings.appearance.panelWidth, in: 560...900, step: 20).frame(width: 240) }
                Toggle("Show reasoning and details", isOn: $model.settings.appearance.showReasoning)
                Toggle("Show latency chips", isOn: $model.settings.appearance.showLatencyChips)
            }
        }
        .formStyle(.grouped)
    }
}

/// Live preview: the agent cursor glides between two targets and clicks.
struct CursorPreview: View {
    @Environment(AppModel.self) private var model
    @State private var left = true
    @State private var pulse = 0
    var body: some View {
        GeometryReader { g in
            let a = CGPoint(x: g.size.width * 0.25, y: g.size.height * 0.55), b = CGPoint(x: g.size.width * 0.72, y: g.size.height * 0.4)
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)).frame(width: 110, height: 30).position(a)
                    .overlay(Text("Cancel").font(.system(size: 12)).position(a))
                RoundedRectangle(cornerRadius: 8).fill(model.theme.primary.opacity(0.8)).frame(width: 110, height: 30).position(b)
                    .overlay(Text("Save").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).position(b))
                TargetHighlight(rect: CGRect(x: (left ? a : b).x - 59, y: (left ? a : b).y - 19, width: 118, height: 38))
                AgentCursor(style: model.settings.appearance.cursorStyle, point: left ? a : b, glideMs: 480 * model.settings.appearance.animationSpeed,
                            intent: CursorIntent(kind: .click, verb: "Clicking", object: left ? "Cancel" : "Save", symbol: "cursorarrow.click"), pulse: pulse)
            }
            .environment(\.theme, model.theme)
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                left.toggle()
                try? await Task.sleep(nanoseconds: UInt64(520 * model.settings.appearance.animationSpeed * 1_000_000))
                pulse += 1
            }
        }
    }
}

struct ShortcutsPane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                ShortcutRow(title: "Show command bar", value: $model.settings.hotkeys.summon)
                ShortcutRow(title: "Talk", value: $model.settings.hotkeys.pushToTalk)
                ShortcutRow(title: "Emergency stop", value: $model.settings.hotkeys.emergencyStop)
                LabeledContent("Stop while acting") { Text("⎋ ⎋  (Escape twice)").foregroundStyle(.secondary) }
            } footer: {
                Text("Shortcuts work system-wide without extra permissions. Escape-twice detection needs Input Monitoring.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutRow: View {
    var title: String
    @Binding var value: String
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(title) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? "Type shortcut…" : (HotkeyCenter.Hotkey(value)?.description ?? value))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .frame(minWidth: 120)
            }
            .buttonStyle(.bordered)
            .tint(recording ? .accentColor : nil)
        }
    }

    func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            var mods: [String] = []
            if e.modifierFlags.contains(.control) { mods.append("control") }
            if e.modifierFlags.contains(.option) { mods.append("option") }
            if e.modifierFlags.contains(.shift) { mods.append("shift") }
            if e.modifierFlags.contains(.command) { mods.append("command") }
            let key: String? = switch e.keyCode {
            case 49: "space"
            case 53: nil
            case 36: "return"
            case 47: "period"
            default: e.charactersIgnoringModifiers?.lowercased()
            }
            if let key, !mods.isEmpty { value = (mods + [key == "." ? "period" : key]).joined(separator: "+") }
            stop()
            return nil
        }
    }

    func stop() {
        recording = false
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
    }
}

struct ExecutionPane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Form {
            Section("Architecture") {
                Picker("Default", selection: $model.settings.execution.architecture) {
                    ForEach(Architecture.allCases) { Text($0.title).tag($0) }
                }
                Text(model.settings.execution.architecture.summary).font(.system(size: 12)).foregroundStyle(.secondary)
                LabeledContent("Speed vs. cost") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Slider(value: Binding(get: { log10(model.settings.execution.msPerUSD) }, set: { model.settings.execution.msPerUSD = pow(10, $0) }), in: 4...7)
                            .frame(width: 220)
                        Text("Wait up to \(String(format: "%.1f", model.settings.execution.msPerUSD / 100_000)) s to save 1¢").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Acting") {
                Toggle("Compact actions for small self-hosted text models (experimental)", isOn: $model.settings.execution.compactActions)
                Picker("Cursor speed", selection: $model.settings.execution.cursorSpeed) {
                    ForEach(CursorMotion.Speed.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.segmented)
                Stepper("Actions per model turn: \(model.settings.execution.maxBatchSize)", value: $model.settings.execution.maxBatchSize, in: 1...8)
                Toggle("Wait for the screen to settle (instead of a fixed delay)", isOn: $model.settings.execution.settleDetection)
                Toggle(isOn: $model.settings.execution.revalidateFreshness) {
                    VStack(alignment: .leading) {
                        Text("Re-check practice targets before every action")
                        Text("Prevents clicks on things that moved or were covered. Turn off only for research ablations.").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Vision") {
                Picker("Screenshot size", selection: $model.settings.execution.screenshotLongEdge) {
                    Text("1024 px").tag(1024); Text("1280 px").tag(1280); Text("1440 px").tag(1440); Text("1920 px").tag(1920)
                }
                Toggle("Attach the settled screen to results automatically", isOn: $model.settings.execution.autoAttachFrame)
                Toggle("Read text with OCR when an app exposes little accessibility", isOn: $model.settings.execution.ocrFallback)
            }
        }
        .formStyle(.grouped)
    }
}

struct PermissionsPane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Form {
            Section {
                ForEach(Permissions.Kind.allCases, id: \.self) { k in
                    let st = model.permissions[k] ?? .notDetermined
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: st == .granted ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(st == .granted ? Theme.success : .secondary).font(.system(size: 16))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(k.title).font(.system(size: 13, weight: .medium))
                            Text(k.purpose).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if st != .granted {
                            Button(st == .notDetermined ? "Request" : "Open Settings") {
                                Task {
                                    if st == .notDetermined || k == .accessibility { await Permissions.request(k) } else { Permissions.openSettings(k) }
                                    try? await Task.sleep(nanoseconds: 600_000_000)
                                    model.refreshPermissions()
                                }
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            } footer: {
                Text("Requests appear only when you click. The sandbox needs none of these. macOS may require relaunching OpenDive after granting Screen Recording.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { model.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshPermissions() }
    }
}

struct ResearchPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Show routing scores", isOn: $model.settings.research.showRouteScores)
                Picker("Change-detection rate", selection: $model.settings.research.captureFPS) {
                    Text("10 fps").tag(10); Text("20 fps").tag(20); Text("30 fps").tag(30); Text("60 fps").tag(60)
                }
                Button("Open research inspector") { openWindow(id: "inspector") }
            } footer: {
                Text("The inspector shows every event, routing decision, policy check and latency for the current task, and can run the benchmark suite in the sandbox.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AboutPane: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            AgentOrb(active: true, listening: false).frame(width: 64, height: 64).environment(\.theme, model.theme)
            Text("OpenDive").font(.display(28)).tracking(-0.6)
            Text("An open-source desktop assistant for the models you choose.\nResearch software — not affiliated with any model provider.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Text("Settings: ~/Library/Application Support/OpenDive · Keys: login Keychain").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

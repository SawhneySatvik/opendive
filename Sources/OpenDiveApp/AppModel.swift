import SwiftUI
import Observation
import Synchronization
import OpenDiveCore
import OpenDiveMac

struct ActivityItem: Identifiable, Equatable {
    enum Kind: Equatable { case thinking, action, info, warning, error, route, user, done }
    enum Status: Equatable { case running, ok, failed, blocked, neutral }
    let id = UUID()
    var kind: Kind
    var icon: String
    var title: String
    var detail: String?
    var status: Status
    var latencyMs: Double?
    var actionID: UUID?
}

struct TaskSummaryInfo: Equatable {
    var outcome: TaskOutcome
    var text: String
    var durationMs: Double
    var actions: Int
    var modelCalls: Int
    var costUSD: Double
    var costKnown: Bool
    var architecture: Architecture
}

struct PendingConfirmation: Identifiable {
    var id: UUID { request.actionID }
    let request: ConfirmationRequest
    let started: Date
    let continuation: CheckedContinuation<Bool, Never>
}

struct TimedEvent: Identifiable {
    let id = UUID()
    var ms: Double
    var name: String
    var detail: String
}

struct ProviderStatus: Equatable {
    var hasKey = false
    var reachable: Bool?
    var checking = false
    var discovered: [ModelDiscovery.Found] = []
    var message = ""
    var test: String?
}

/// Single source of truth for the UI. Everything here runs on the main actor; agent events
/// arrive through an ordered stream.
@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let runtime = AgentRuntime()
    var settings: OpenDiveSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }

    // Command
    var input = ""
    var mode: InteractionMode
    var target: ControlTarget
    var architectureOverride: Architecture?

    // Session
    private(set) var isRunning = false
    private(set) var phase: TaskPhase = .idle
    var pausedReason: String?
    var activity: [ActivityItem] = []
    var summary: TaskSummaryInfo?
    var confirmation: PendingConfirmation?
    var notes: [String] = []
    var routeLabel: String?
    var modelLabel: String?
    var perceptionMs: Double?
    var lastModelMs: Double?
    var framesSent = 0
    var framesSkipped = 0
    var taskCost = 0.0
    var streamingMessage: String?
    var timeline: [TimedEvent] = []
    var routing: [RoutingDecision] = []
    var lastReport: TaskReport?
    var lastModels: [String] = []
    var history: [String] = []
    private let historyStore = KeychainCredentialStore(service: "dev.opendive.history")
    var instruction = ""
    var startedAt = Date()
    var preview: CommandPreview?
    var previewError: String?
    var snapshotState: CompanionState?
    private var runningTask: Task<Void, Never>?
    private var previewTimer: Task<Void, Never>?
    private var approvedPlan = false

    // Overlay
    var cursorPoint: CGPoint?
    var cursorGlideMs = 0.0
    /// What the agent pointer's pill says ("Clicking Send"); nil hides the pill.
    var cursorIntent: CursorIntent?
    var clickPulse = 0
    private var pendingClick: UUID?
    var highlight: CGRect?
    var annotations: [Annotation] = []
    var agentActive = false

    // Sandbox
    var sandbox: SimDesktop
    var sandboxImage: CGImage?
    let sandboxScreen = CGSize(width: 1440, height: 900)

    // System
    var permissions: [Permissions.Kind: Permissions.Status] = [:]
    var providerStatus: [String: ProviderStatus] = [:]
    var spend: SpendLedger.Snapshot
    let voice = VoiceController()
    var appleModel: (available: Bool, reason: String) = AppleOnDeviceModel.availability

    private var saveTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var eventContinuation: AsyncStream<AgentEvent>.Continuation?
    private var taskStartNs: UInt64 = 0
    private let clock = SystemMonotonicClock()

    init() {
        let s = runtime.settings
        settings = s
        mode = s.safety.defaultMode
        target = s.safety.target
        sandbox = runtime.makeSandbox()
        spend = runtime.ledger.snapshot
        if s.privacy.keepHistory, let saved = historyStore.apiKey(for: "recent"),
           let list = try? JSONDecoder().decode([String].self, from: Data(saved.utf8)) {
            history = Array(list.prefix(12))
        }
        refreshPermissions()
        voice.onFinal = { [weak self] text in self?.voiceFinal(text) }
        voice.onStop = { [weak self] in self?.stop(reason: "you said stop") }
        voice.isAgentRunning = { [weak self] in self?.isRunning ?? false }
        voice.makeSarvam = { [weak self] in self?.sarvamSpeech() }
        voice.authorizeSpend = { [weak self] in try self?.runtime.ledger.authorize(isLocal: false) }
        voice.recordSpend = { [weak self] usd in self?.runtime.ledger.record(costUSD: usd, isLocal: false) }
        voice.bargeInEnabled = s.voice.bargeIn
        voice.liveInterpretation = s.voice.liveInterpretation
        voice.provider = s.voice.provider
        voice.sarvamLanguage = s.voice.sarvamLanguage
        voice.sarvamSpeaker = s.voice.sarvamSpeaker
        voice.sarvamReplyLanguage = s.voice.sarvamReplyLanguage
        renderSandbox()
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) {
            Task { await refreshProviders(probe: true) }
        }
    }

    var theme: Theme {
        Theme(accent: settings.appearance.theme, speed: settings.appearance.animationSpeed,
              reduceMotion: settings.appearance.reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    var suiteSummary: [String] { runtime.suite(settings).describe() }
    var suiteIssues: [String] { runtime.suite(settings).issues }

    // MARK: Settings

    private func settingsChanged(from old: OpenDiveSettings) {
        saveTask?.cancel()
        let s = settings
        saveTask = Task { [runtime] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            try? runtime.update(s)
        }
        if s.cancelsVoiceSession(comparedTo: old) { voice.cancel() }
        if !s.voice.speakReplies && old.voice.speakReplies { voice.silence() }
        if !s.privacy.keepHistory && old.privacy.keepHistory { clearHistory(); historyStore.delete("recent") }
        if s.appearance.showInMenuBar != old.appearance.showInMenuBar || s.onboardingComplete != old.onboardingComplete {
            applyMenuPlacement()
        }
        if s.hotkeys != old.hotkeys { HotkeyBinder.apply(self) }
        voice.bargeInEnabled = s.voice.bargeIn
        voice.liveInterpretation = s.voice.liveInterpretation
        voice.provider = s.voice.provider
        voice.sarvamLanguage = s.voice.sarvamLanguage
        voice.sarvamSpeaker = s.voice.sarvamSpeaker
        voice.sarvamReplyLanguage = s.voice.sarvamReplyLanguage
        if s.appearance.panelPlacement != old.appearance.panelPlacement || s.appearance.panelWidth != old.appearance.panelWidth {
            if PanelController.shared.visible { PanelController.shared.show() }
        }
        if s.appearance.mode != old.appearance.mode { applyAppearance() }
        if s.budget != old.budget { runtime.ledger.setLimits(s.budget.limits); spend = runtime.ledger.snapshot }
    }

    var menuInserted: Bool {
        get { settings.appearance.showInMenuBar || !settings.onboardingComplete }
        set {
            guard settings.onboardingComplete, newValue != settings.appearance.showInMenuBar else { return }
            settings.appearance.showInMenuBar = newValue
        }
    }

    func applyMenuPlacement() {
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) else { return }
        NSApp.setActivationPolicy(menuInserted ? .accessory : .regular)
    }

    func applyAppearance() {
        switch settings.appearance.mode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func refreshPermissions() { permissions = Permissions.all }

    // MARK: Providers

    func refreshProviders(probe: Bool) async {
        appleModel = AppleOnDeviceModel.availability
        for e in settings.providers {
            var st = providerStatus[e.id] ?? ProviderStatus()
            st.hasKey = e.credentialKey.map { runtime.credentials.apiKey(for: $0) != nil } ?? true
            if e.kind == .appleOnDevice {
                st.reachable = appleModel.available
                st.message = appleModel.available ? "Ready on this Mac" : appleModel.reason.prefix(1).uppercased() + appleModel.reason.dropFirst()
            } else if !e.isLocal {
                st.message = st.hasKey ? "Key saved in Keychain" : "Add an API key"
            }
            providerStatus[e.id] = st
            if probe, e.isOnDevice, e.enabled, e.kind == .openaiCompatible { await discover(e.id, quiet: true) }
        }
    }

    func discover(_ id: String, quiet: Bool = false) async {
        guard let e = settings.provider(id), e.connectionIssue(settings.privacy) == nil else { return }
        providerStatus[id, default: ProviderStatus()].checking = true
        do {
            let found = try await ModelDiscovery.list(e, credentials: runtime.credentials)
            var st = providerStatus[id] ?? ProviderStatus()
            st.discovered = found
            st.reachable = true
            st.message = found.isEmpty ? "Connected — no models installed" : "\(found.count) model\(found.count == 1 ? "" : "s") available"
            st.checking = false
            providerStatus[id] = st
            if let i = settings.providers.firstIndex(where: { $0.id == id }) {
                var p = settings.providers[i]
                p.models = Array(Set(p.models + found.map(\.id))).sorted()
                for f in found where f.vision == true && !p.visionModels.contains(f.id) { p.visionModels.append(f.id) }
                if p != settings.providers[i] { settings.providers[i] = p }
            }
        } catch {
            var st = providerStatus[id] ?? ProviderStatus()
            st.reachable = false
            st.checking = false
            st.message = e.isLocal ? "Not running" : (quiet ? st.message : "\(error)")
            providerStatus[id] = st
        }
    }

    func test(role: ModelRole) async {
        guard let ref = settings.roles[role], let e = settings.provider(ref.provider) else { return }
        guard e.enabled, e.connectionIssue(settings.privacy) == nil else { return }
        let f = runtime.factory()
        guard let m = f.structured(e, ref.model) else {
            providerStatus[e.id, default: ProviderStatus()].test = "\(role.title): computer-use models are tested on first use"
            return
        }
        providerStatus[e.id, default: ProviderStatus()].test = "Testing \(ref.model)…"
        let r = await ModelDiscovery.smokeTest(GuardedStructuredModel(m, ledger: runtime.ledger))
        providerStatus[e.id, default: ProviderStatus()].test = r.ok ? "✓ \(ref.model) answered in \(Int(r.latencyMs)) ms" : "✕ \(r.detail)"
        spend = runtime.ledger.snapshot
    }

    func saveKey(_ key: String, for e: ProviderEntry) {
        guard let k = e.credentialKey else { return }
        do {
            try runtime.keychain.set(key, for: k)
            providerStatus[e.id, default: ProviderStatus()].message = "Key saved in Keychain"
        } catch {
            providerStatus[e.id, default: ProviderStatus()].message = "Could not save: \(error)"
        }
        Task { await refreshProviders(probe: false) }
    }

    func removeKey(for e: ProviderEntry) {
        guard let k = e.credentialKey else { return }
        runtime.keychain.delete(k)
        Task { await refreshProviders(probe: false) }
    }

    // MARK: Commands

    func clearHistory() {
        history = []
        if settings.privacy.keepHistory { historyStore.delete("recent") }
    }

    func cancelPreview() {
        previewTimer?.cancel()
        previewTimer = nil
        preview = nil
        previewError = nil
    }

    func approvePreview(_ id: UUID) {
        guard let plan = preview, plan.id == id, plan.mode == mode, plan.target == target,
              plan.expires > Date() else { cancelPreview(); return }
        cancelPreview()
        launch(plan.instruction, reviewed: true)
    }

    func submit() {
        guard !voice.transcribing else { return }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard preview == nil, confirmation == nil else { return }
        input = ""
        if isRunning {
            if confirmation == nil && pausedReason == nil, IntentSpeculator.stopPhrases.contains(text.lowercased()) { stop(reason: "you typed stop"); return }
            if approvedPlan { stop(reason: "Plan changed. Preview a new command to continue."); return }
            runtime.correct(text)
            appendActivity(ActivityItem(kind: .user, icon: "arrow.uturn.right", title: text, detail: "Correction", status: .neutral))
            // Only the explicit Resume button may resume a paused task.
        } else {
            start(text)
        }
    }

    func start(_ instruction: String) {
        guard !isRunning, preview == nil else { return }
        previewError = nil
        if settings.safety.previewForms && mode != .assist {
            voice.cancel()
            let parsed = IntentParser.parse(instruction)
            guard parsed.confidence == 1, !parsed.steps.contains(.stop) else {
                previewError = "Cannot preview this command with rules. No actions taken."
                input = instruction
                return
            }
            let timeout = min(300, max(1, settings.safety.confirmationTimeoutSeconds))
            preview = CommandPreview(instruction: instruction, steps: parsed.steps.map(IntentText.describe),
                                     mode: mode, target: target, expires: Date().addingTimeInterval(timeout))
            previewTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                self?.cancelPreview()
            }
            return
        }
        launch(instruction, reviewed: false)
    }

    private func launch(_ instruction: String, reviewed: Bool) {
        guard !isRunning else { return }
        voice.silence()
        self.instruction = instruction
        startedAt = Date()
        approvedPlan = reviewed
        // Respect a privacy change even when Submit beats the debounced settings save.
        do { try runtime.update(settings) } catch {
            previewError = "Could not save current settings. No actions taken."
            return
        }
        history.removeAll { $0 == instruction }
        history.insert(instruction, at: 0)
        if history.count > 12 { history.removeLast() }
        if settings.privacy.keepHistory, !SecretHeuristics.containsSecret(instruction),
           let data = try? JSONEncoder().encode(history.filter { !SecretHeuristics.containsSecret($0) }) {
            try? historyStore.set(String(decoding: data, as: UTF8.self), for: "recent")
        }
        resetSession()
        isRunning = true
        agentActive = mode != .assist
        appendActivity(ActivityItem(kind: .user, icon: "text.bubble", title: instruction, status: .neutral))
        let (stream, cont) = AsyncStream<AgentEvent>.makeStream(bufferingPolicy: .unbounded)
        eventContinuation = cont
        let drain = Task { for await e in stream { self.handle(e) } }
        let req = RunRequest(instruction: instruction, mode: mode, target: target, architecture: reviewed ? .deterministic : architectureOverride)
        let surface = AppSurface(sandboxPacing: target == .sandbox)
        let sim: SimDesktop? = target == .sandbox ? sandbox : nil
        let runtime = self.runtime
        taskStartNs = clock.nowNs()
        runningTask = Task {
            let result = await runtime.run(req, surface: surface, sandbox: sim) { cont.yield($0) }
            cont.finish()
            await drain.value
            self.finish(result)
        }
        if target == .live { OverlayController.shared.show() }
    }

    private func resetSession() {
        activity = []
        lastReport = nil
        phase = .observing
        summary = nil
        notes = []
        routeLabel = nil
        modelLabel = nil
        framesSent = 0
        framesSkipped = 0
        taskCost = 0
        timeline = []
        routing = []
        pausedReason = nil
        streamingMessage = nil
        highlight = nil
        annotations = []
    }

    private func finish(_ r: RunResult) {
        pendingClick = nil
        runningTask = nil
        if r.report?.outcome == .cancelled || r.report?.outcome == .failed { voice.cancel() }
        eventContinuation?.finish()
        eventContinuation = nil
        isRunning = false
        agentActive = false
        notes = r.notes
        lastModels = r.models
        if let rep = r.report {
            if rep.outcome == .completed && settings.voice.speakReplies { voice.speak(rep.summary, locale: settings.voice.locale) }
            lastReport = rep
            summary = TaskSummaryInfo(outcome: rep.outcome, text: rep.summary, durationMs: rep.durationMs, actions: rep.actionsExecuted,
                                      modelCalls: rep.modelCalls, costUSD: rep.costUSD, costKnown: rep.costKnown, architecture: r.architecture)
        }
        if let c = confirmation { c.continuation.resume(returning: false); confirmation = nil }
        spend = runtime.ledger.snapshot
        withAnimation(theme.ease(0.6)) { highlight = nil }
        Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if !self.isRunning {
                withAnimation(self.theme.ease(0.5)) { self.cursorPoint = nil; self.cursorIntent = nil }
                if self.target == .live && self.annotations.isEmpty { OverlayController.shared.hideIfIdle() }
            }
        }
        renderSandbox()
    }

    func stop(reason: String = "stopped by you") {
        pendingClick = nil
        cursorPoint = nil
        cursorIntent = nil
        highlight = nil
        cancelPreview()
        clearAnnotations()
        runningTask?.cancel()
        runtime.stop(reason: reason)
        if let c = confirmation { c.continuation.resume(returning: false); confirmation = nil }
        voice.cancel()
    }

    func resume() {
        runtime.resume()
        withAnimation(theme.spring()) { pausedReason = nil }
    }

    func resolveConfirmation(_ approved: Bool) {
        guard let c = confirmation else { return }
        withAnimation(theme.spring()) { confirmation = nil }
        cursorIntent = approved ? .thinking : nil
        c.continuation.resume(returning: approved)
    }

    // Called by AppSurface.
    func presentConfirmation(_ r: ConfirmationRequest, _ c: CheckedContinuation<Bool, Never>) {
        voice.cancel()
        if let old = confirmation { old.continuation.resume(returning: false) }
        withAnimation(theme.spring()) { confirmation = PendingConfirmation(request: r, started: Date(), continuation: c) }
        cursorIntent = .waiting
        PanelController.shared.show()
        NSSound(named: "Tink")?.play()
    }

    func cancelConfirmation(_ id: UUID) {
        guard let c = confirmation, c.id == id else { return }
        withAnimation(theme.spring()) { confirmation = nil }
        c.continuation.resume(returning: false)
        appendActivity(ActivityItem(kind: .warning, icon: "clock.badge.xmark", title: "Confirmation timed out", detail: "Nothing was done.", status: .blocked))
    }

    func agentWillAct(_ p: ActionProposal, point: CGPoint?, glideMs: Double) {
        cursorGlideMs = glideMs
        if let point { cursorPoint = point }
        highlight = Self.rect(of: p)
        cursorIntent = CursorIntent.of(p)
        pendingClick = nil
        guard point != nil else { return }
        switch p.kind {
        case .click, .press: pendingClick = p.id
        default: break
        }
    }

    static func rect(of p: ActionProposal) -> CGRect? {
        switch p.target {
        case .element(let e): return e.frame
        case .point(let pt): return CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28)
        case .none: return nil
        }
    }

    func addAnnotation(_ a: Annotation) {
        withAnimation(theme.spring()) { annotations.append(a) }
        if target == .live { OverlayController.shared.show() }
    }

    func clearAnnotations() {
        withAnimation(theme.ease(0.3)) { annotations = [] }
    }

    // MARK: Voice

    func toggleListening() {
        if voice.listening { voice.finish() } else { startListening() }
    }

    func startListening(handsFree: Bool = false) {
        guard settings.voice.enabled, preview == nil, confirmation == nil else { return }
        PanelController.shared.show()
        voice.begin(localeID: settings.voice.locale, handsFreeSeconds: handsFree ? settings.voice.handsFreeSeconds : nil)
    }

    /// Sarvam speech client, or nil when the user hasn't stored a Sarvam key or Local-only is on.
    func sarvamSpeech() -> SarvamSpeech? {
        guard !settings.privacy.localOnly, let key = runtime.credentials.apiKey(for: "sarvam"), !key.isEmpty else { return nil }
        return SarvamSpeech(apiKey: key)
    }

    private func voiceFinal(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, pausedReason == nil, confirmation == nil, preview == nil else { return }
        input = t
        submit()
    }

    // MARK: Sandbox

    func resetSandbox() {
        guard !isRunning else { return }
        sandbox = runtime.makeSandbox()
        annotations = []
        renderSandbox()
    }

    func renderSandbox() {
        renderTask?.cancel()
        let sim = sandbox
        renderTask = Task {
            guard let img = try? await sim.screenshot(limits: .generic, preferredLongEdge: CommandLine.arguments.contains("--film") ? 2880 : 1440, region: nil),
                  let src = CGImageSourceCreateWithData(img.data as CFData, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil), !Task.isCancelled else { return }
            self.sandboxImage = cg
        }
    }

    // MARK: Events

    private func appendActivity(_ a: ActivityItem) {
        withAnimation(theme.spring(0.32)) {
            activity.append(a)
            if activity.count > 80 { activity.removeFirst(activity.count - 80) }
        }
    }

    private func updateActivity(where match: (ActivityItem) -> Bool, _ change: (inout ActivityItem) -> Void) {
        guard let i = activity.lastIndex(where: match) else { return }
        withAnimation(theme.spring(0.28)) { change(&activity[i]) }
    }

    func handle(_ event: AgentEvent) {
        let ms = event.timestampNs > taskStartNs ? Double(event.timestampNs - taskStartNs) / 1e6 : 0
        timeline.append(TimedEvent(ms: ms, name: event.kindName, detail: EventText.detail(event.kind)))
        if timeline.count > 3000 { timeline.removeFirst(500) }
        switch event.kind {
        case .phase(_, let to):
            phase = to
            if to == .paused, pausedReason == nil { withAnimation(theme.spring()) { pausedReason = "Paused" } }
        case .observation(_, _, _, _, let latency, _):
            perceptionMs = latency
        case .routing(let d):
            routing.append(d)
            if let r = d.chosen {
                routeLabel = EventText.route(r)
                appendActivity(ActivityItem(kind: .route, icon: "arrow.triangle.branch", title: "Route: \(EventText.route(r))", detail: d.explanation, status: .neutral))
            }
        case .frameSkipped: framesSkipped += 1
        case .invalidModelReply: break
        case .modelRequest(let provider, let model, let images, _):
            framesSent += images
            modelLabel = "\(provider) · \(model)"
            updateActivity(where: { $0.kind == .thinking && $0.status == .running }) { $0.status = .neutral }
            appendActivity(ActivityItem(kind: .thinking, icon: "sparkles", title: images > 0 ? "Looking at the screen…" : "Thinking…",
                                        detail: model, status: .running))
            cursorIntent = images > 0 ? .looking : .thinking
        case .modelResponse(_, _, let latency, _, let inTok, let outTok, _, let cost, _, _):
            lastModelMs = latency
            taskCost += cost
            updateActivity(where: { $0.kind == .thinking && $0.status == .running }) {
                $0.status = .ok
                $0.title = "Thought"
                $0.latencyMs = latency
                $0.detail = "\(inTok + outTok) tokens\(cost > 0 ? String(format: " · $%.4f", cost) : "")"
            }
        case .proposal(let p):
            let (icon, title) = ActionText.describe(p)
            appendActivity(ActivityItem(kind: .action, icon: icon, title: title, detail: p.rationale.isEmpty ? nil : p.rationale, status: .running, actionID: p.id))
        case .policy(let id, let decision, let risk, let reasons, _):
            if decision == "deny" {
                updateActivity(where: { $0.actionID == id }) { $0.status = .blocked; $0.detail = reasons.first ?? "Blocked by policy (\(risk))" }
            }
        case .confirmationRequested:
            break
        case .confirmationResolved(let id, let approved, _):
            updateActivity(where: { $0.actionID == id }) { if !approved { $0.status = .blocked; $0.detail = "You declined" } }
        case .executed(let id, _, let status, let latency, let semantic):
            if pendingClick == id {
                pendingClick = nil
                if status == "ok" { clickPulse += 1 }
            }
            updateActivity(where: { $0.actionID == id }) {
                $0.status = status == "ok" ? .ok : .failed
                $0.latencyMs = latency
                if status != "ok" { $0.detail = status } else if semantic { $0.detail = ($0.detail.map { $0 + " · " } ?? "") + "via accessibility" }
            }
            if target == .sandbox { renderSandbox() }
        case .verification(let id, let result, _, let detail):
            if result == .unsatisfied, let id {
                updateActivity(where: { $0.actionID == id }) { $0.status = .failed; $0.detail = detail }
            }
        case .recovery(let reason, let attempt):
            appendActivity(ActivityItem(kind: .warning, icon: "arrow.counterclockwise", title: "Recovering (attempt \(attempt))", detail: reason, status: .neutral))
        case .userIntervention(let kind):
            withAnimation(theme.spring()) { pausedReason = "Paused — \(kind)" }
            cursorIntent = .paused
            NSSound(named: "Pop")?.play()
        case .userCorrection:
            break
        case .transcript:
            break
        case .cancellation(let reason, let us):
            appendActivity(ActivityItem(kind: .warning, icon: "stop.circle", title: "Stopped", detail: "\(reason) · halted in \(EventText.us(us))", status: .blocked))
            withAnimation(theme.spring()) { pausedReason = nil; agentActive = false }
        case .message(let m):
            streamingMessage = m
            appendActivity(ActivityItem(kind: .info, icon: "info.circle", title: m, status: .neutral))
        case .error(let m):
            appendActivity(ActivityItem(kind: .error, icon: "exclamationmark.triangle", title: m, status: .failed))
        case .taskFinished(let outcome, _, _, _, _, let s):
            if outcome == .completed { cursorIntent = .done }
            updateActivity(where: { $0.kind == .thinking && $0.status == .running }) { $0.status = .neutral }
            appendActivity(ActivityItem(kind: .done, icon: outcome == .completed ? "checkmark.seal.fill" : (outcome == .cancelled ? "stop.circle.fill" : "xmark.octagon.fill"),
                                        title: s.isEmpty ? outcome.rawValue.capitalized : s, status: outcome == .completed ? .ok : .failed))
        case .taskStarted:
            break
        }
    }
}

/// Bridges orchestrator UI hooks onto the main actor.
struct AppSurface: InteractionSurface {
    var sandboxPacing: Bool

    final class CancelFlag: Sendable {
        let flag = Mutex(false)
    }

    func requestConfirmation(_ r: ConfirmationRequest) async -> Bool {
        let cancelled = CancelFlag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                Task { @MainActor in
                    if cancelled.flag.withLock({ $0 }) { c.resume(returning: false) } else { AppModel.shared.presentConfirmation(r, c) }
                }
            }
        } onCancel: {
            cancelled.flag.withLock { $0 = true }
            Task { @MainActor in AppModel.shared.cancelConfirmation(r.actionID) }
        }
    }

    func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async {
        await MainActor.run { AppModel.shared.agentWillAct(p, point: point, glideMs: glideMs) }
        // In the sandbox the "real" action is instantaneous: let the cursor arrive first.
        // Recording: --film waits until the harness has captured this state; --demo holds a little longer.
        if CommandLine.arguments.contains("--film") { await Snapshots.filmWait(frames: 3); return }
        if sandboxPacing, point != nil { try? await Task.sleep(nanoseconds: UInt64((glideMs + (CommandLine.arguments.contains("--demo") ? 850 : 90)) * 1_000_000)) }
    }

    func annotate(_ a: Annotation) async { await MainActor.run { AppModel.shared.addAnnotation(a) } }
    func clearAnnotations() async { await MainActor.run { AppModel.shared.clearAnnotations() } }
    func status(_ text: String, phase: TaskPhase) async {}
}

enum ActionText {
    static func name(_ p: ActionProposal) -> String? {
        if case .element(let e) = p.target, !e.name.isEmpty { return "“\(e.name)”" }
        return nil
    }

    static func describe(_ p: ActionProposal) -> (String, String) {
        let n = name(p)
        switch p.kind {
        case .press, .click(.left, 1, _): return ("cursorarrow.click", "Click \(n ?? "here")")
        case .click(.right, _, _): return ("contextualmenu.and.cursorarrow", "Right-click \(n ?? "here")")
        case .click(_, let c, _): return ("cursorarrow.click.2", c >= 3 ? "Select all in \(n ?? "field")" : "Double-click \(n ?? "here")")
        case .setValue(let v): return ("character.cursor.ibeam", "Set \(n ?? "field") to “\(v.prefix(40))”")
        case .typeText(let t): return ("keyboard", "Type “\(t.prefix(40))”")
        case .keyPress(let k, let r): return ("command", "Press \(HotkeyCenter.Hotkey(key: k.key, modifiers: k.modifiers))\(r > 1 ? " ×\(r)" : "")")
        case .holdKey(let k, let s): return ("command", "Hold \(k.key) for \(String(format: "%.1f", s)) s")
        case .activateApp(let a): return ("app.badge", "Open \(a)")
        case .scroll(_, let dy, _): return ("scroll", dy > 0 ? "Scroll down" : (dy < 0 ? "Scroll up" : "Scroll"))
        case .drag: return ("hand.draw", "Drag \(n ?? "item")")
        case .wait(let s): return ("hourglass", "Wait \(String(format: "%.1f", s)) s")
        case .focus: return ("scope", "Focus \(n ?? "field")")
        case .annotate(let a): return ("pencil.tip.crop.circle", a.text.map { "Show: \($0)" } ?? "Point to \(n ?? "this")")
        case .clearAnnotations: return ("eraser", "Clear annotations")
        case .observe: return ("eye", "Look at the screen")
        case .zoom: return ("plus.magnifyingglass", "Look closer")
        case .moveMouse: return ("cursorarrow.motionlines", "Move pointer")
        case .mouseDown, .mouseUp: return ("cursorarrow", "Mouse button")
        }
    }
}

enum EventText {
    static func route(_ r: ExecutionRoute) -> String {
        switch r {
        case .deterministic: return "Rules"
        case .semanticLocal: return "Semantic · local"
        case .semanticRemote: return "Semantic · cloud"
        case .visualLocal: return "Vision · local"
        case .visualRemote: return "Vision · cloud"
        }
    }

    static func us(_ us: Double) -> String { us < 1000 ? "\(Int(us)) µs" : String(format: "%.1f ms", us / 1000) }

    static func detail(_ e: AgentEventKind) -> String {
        switch e {
        case .taskStarted(_, let m, let a): return "\(m.rawValue) · \(a)"
        case .phase(let f, let t): return "\(f.rawValue) → \(t.rawValue)"
        case .observation(let v, let n, let o, let c, let l, let s): return "v\(v) · \(n) elements · \(o) OCR · coverage \(Int(c * 100))% · \(String(format: "%.1f", l)) ms · \(s.joined(separator: "+"))"
        case .routing(let d): return d.explanation
        case .frameSkipped: return "Identical frame skipped"
        case .invalidModelReply: return "Invalid structured response"
        case .modelRequest(let p, let m, let i, let c): return "\(p)/\(m) · \(i) image(s) · \(c) chars"
        case .modelResponse(_, let m, let l, _, let it, let ot, let ct, let cost, _, _): return "\(m) · \(Int(l)) ms · in \(it) (cached \(ct)) · out \(ot) · $\(String(format: "%.4f", cost))"
        case .proposal(let p): return ActionText.describe(p).1
        case .policy(_, let d, let r, let reasons, let us): return "\(d) · risk \(r) · \(String(format: "%.0f", us)) µs\(reasons.isEmpty ? "" : " · " + reasons.joined(separator: "; "))"
        case .confirmationRequested(_, let s): return s
        case .confirmationResolved(_, let a, let w): return "\(a ? "approved" : "declined") after \(Int(w)) ms"
        case .executed(_, let k, let s, let l, let sem): return "\(k) · \(s) · \(String(format: "%.1f", l)) ms\(sem ? " · AX" : "")"
        case .verification(_, let r, let s, let d): return "\(r) · settle \(Int(s)) ms · \(d)"
        case .recovery(let r, let a): return "#\(a) \(r)"
        case .userIntervention(let k): return k
        case .userCorrection(let t): return t
        case .transcript(let t, let f): return "\(f ? "final" : "partial"): \(t)"
        case .cancellation(let r, let us): return "\(r) · \(EventText.us(us))"
        case .message(let m): return m
        case .error(let m): return m
        case .taskFinished(let o, let d, let a, let m, let c, _): return "\(o.rawValue) · \(Int(d)) ms · \(a) actions · \(m) model calls · $\(String(format: "%.4f", c))"
        }
    }
}

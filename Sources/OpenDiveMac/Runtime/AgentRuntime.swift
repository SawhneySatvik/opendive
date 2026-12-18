import Foundation
import AppKit
import OpenDiveCore

public struct RunRequest: Sendable {
    public var instruction: String
    public var mode: InteractionMode
    public var target: ControlTarget
    public var architecture: Architecture?
    public var localPlan: (any LocalPlanProvider)?
    public var reviewedPlan: Bool
    public init(instruction: String, mode: InteractionMode, target: ControlTarget, architecture: Architecture? = nil,
                reviewedPlan: Bool = false, localPlan: (any LocalPlanProvider)? = nil) {
        self.localPlan = localPlan
        self.instruction = instruction
        self.mode = mode
        self.target = target
        self.architecture = architecture
        self.reviewedPlan = reviewedPlan
    }
}

public struct RunResult: Sendable {
    public var report: TaskReport?
    public var architecture: Architecture
    public var notes: [String]
    public var models: [String]
}

/// Everything needed to run tasks from settings: credentials, budgets, providers, perception,
/// execution, intervention. Shared by the app and the CLI.
public final class AgentRuntime: @unchecked Sendable {
    public let store: SettingsStore
    public let keychain: KeychainCredentialStore
    public let credentials: any CredentialStore
    public let ledger: SpendLedger
    public let ax = AccessibilityInspector()
    public let observer: MacDesktopObserver
    public let backend: MacActionBackend
    public let intervention = InterventionMonitor()
    private let lock = NSLock()
    private var orchestrator: Orchestrator?
    private var traceStore: TraceStore?
    private var cachedSettings: OpenDiveSettings
    public let clock = SystemMonotonicClock()

    public init(store: SettingsStore = SettingsStore()) {
        self.store = store
        keychain = KeychainCredentialStore()
        credentials = ChainedCredentialStore([keychain, EnvironmentCredentialStore()])
        let s = store.load()
        cachedSettings = s
        ledger = SpendLedger(limits: s.budget.limits, url: SettingsStore.defaultDirectory.appendingPathComponent("spend.json"))
        observer = MacDesktopObserver(ax: ax)
        backend = MacActionBackend(ax: ax)
    }

    public var settings: OpenDiveSettings { lock.withLock { cachedSettings } }

    public func update(_ s: OpenDiveSettings) throws {
        try store.save(s)
        lock.withLock { cachedSettings = s }
        ledger.setLimits(s.budget.limits)
    }

    public func factory() -> ProviderFactory {
        ProviderFactory(credentials: credentials, ledger: ledger) { _, _ in AppleOnDeviceModel() }
    }

    public func suite(_ s: OpenDiveSettings? = nil) -> ModelSuite { factory().makeSuite(s ?? settings) }

    /// Permissions live control needs that are missing.
    public func missingLivePermissions(mode: InteractionMode) -> [Permissions.Kind] {
        var need: [Permissions.Kind] = [.accessibility, .screenRecording]
        if mode == .assist { need = [.accessibility] }
        return need.filter { Permissions.status($0) != .granted }
    }

    public func makeSandbox(renderer: (any SimRenderer)? = CGSimRenderer()) -> SimDesktop {
        ScenarioSuite.practiceDesktop(renderer: renderer)
    }

    public var isRunning: Bool { lock.withLock { orchestrator != nil } }

    // MARK: Human control (immediate, any thread)

    public func stop(reason: String = "stopped by user") { lock.withLock { orchestrator }?.stop(reason: reason) }
    public func pause(reason: String = "paused by user") { lock.withLock { orchestrator }?.pause(reason: reason) }
    public func resume() { _ = lock.withLock { orchestrator }?.authority.resume() }
    public func correct(_ text: String) { lock.withLock { orchestrator }?.addCorrection(text) }

    // MARK: Run

    public func run(_ req: RunRequest, surface: any InteractionSurface, sandbox: SimDesktop?,
                    restrictedTo app: AppIdentity? = nil, onEvent: @escaping @Sendable (AgentEvent) -> Void) async -> RunResult {
        let s = settings
        let requested = req.reviewedPlan ? .deterministic : (req.architecture ?? s.execution.architecture)
        let local = requested == .adaptive && req.mode != .assist ? req.localPlan : nil
        let suite = requested == .deterministic || local != nil ? ModelSuite() : self.suite(s)
        ledger.beginTask()
        let snap = ledger.snapshot
        let remaining = max(0, min(s.budget.perTaskUSD, s.budget.dailyUSD - snap.dayUSD, s.budget.monthlyUSD - snap.monthUSD))
        let built = StrategyFactory.make(requested, suite: suite, settings: s, remainingBudgetUSD: remaining,
                                         reviewedPlan: req.reviewedPlan)
        var notes = suite.issues.isEmpty ? built.notes : built.notes + suite.issues

        if local != nil { notes = ["Local-only Adaptive with guarded MLX fallback."] }

        let observer: any DesktopObserver
        let backend: any ActionBackend
        if req.target == .live {
            let missing = missingLivePermissions(mode: req.mode)
            guard missing.isEmpty else {
                notes.append("Live control needs: " + missing.map(\.title).joined(separator: ", "))
                return RunResult(report: nil, architecture: built.architecture, notes: notes, models: suite.describe())
            }
            self.observer.ocrWhenSparse = s.execution.ocrFallback
            observer = self.observer
            backend = self.backend
            if !self.observer.capture.isRunning, ScreenCaptureEngine.hasPermission {
                do { try await self.observer.capture.start(fps: s.research.captureFPS) } catch { notes.append("Change detection unavailable: \(error)") }
            }
        } else {
            guard let sandbox else { return RunResult(report: nil, architecture: built.architecture, notes: notes + ["No sandbox"], models: []) }
            observer = sandbox
            backend = sandbox
        }

        let authority = CancellationAuthority()
        authority.grant()
        var options = StrategyFactory.options(s)
        if req.target == .live {
            options.revalidateFreshness = true
            options.forceInputObservation = true
        }
        var grant = StrategyFactory.grant(s, mode: req.mode, target: req.target)
        if let app {
            grant.allowedApps = [app.name]
            grant.restrictedPID = app.pid
            grant.allowShellApps = false
        }
        let orch = Orchestrator(observer: observer, backend: backend, surface: surface, authority: authority,
                                grant: grant, options: options, localPlan: local)
        orch.bus.addSink(onEvent)
        if s.privacy.keepTraces {
            let ts = lock.withLock { () -> TraceStore? in
                // Re-open when the privacy level changed so new events follow the current setting.
                if traceStore == nil || traceStore?.privacy != s.privacy.tracePrivacy {
                    traceStore = try? TraceStore(url: SettingsStore.defaultDirectory.appendingPathComponent("traces.sqlite"), privacy: s.privacy.tracePrivacy)
                }
                return traceStore
            }
            ts?.purge(olderThanDays: s.privacy.traceRetentionDays)
            ts?.attach(to: orch.bus)
        }
        lock.withLock { orchestrator = orch }
        if Task.isCancelled { orch.stop(reason: "Cancelled during startup") }

        // User input always wins while live: pause on activity, stop on double Escape.
        var monitoring = false
        if req.target == .live, req.mode != .assist, InterventionMonitor.hasPermission {
            do {
                try intervention.start(tolerance: s.safety.pointerTolerance) { [weak orch] signal, _ in
                    guard let orch else { return }
                    switch signal {
                    case .emergencyStop where s.safety.doubleEscapeStops:
                        orch.stop(reason: "Escape pressed twice")
                    case .userActivity(let kind) where s.safety.pauseOnUserInput:
                        if orch.authority.isActive { orch.pause(reason: "you used the \(kind)") }
                    default: break
                    }
                }
                monitoring = true
            } catch {
                notes.append("Intervention detection unavailable: \(error)")
            }
        } else if req.target == .live, req.mode != .assist {
            notes.append("Input Monitoring is off: moving the mouse will not pause the agent. Use the stop hotkey or the Stop button.")
        }

        let report = await orch.run(task: TaskSpec(instruction: req.instruction, maxSteps: s.safety.maxStepsPerTask), strategy: built.strategy,
                                    mode: req.mode)
        if monitoring { intervention.stop() }
        authority.stop(reason: "task finished")
        if req.target == .live {
            self.observer.recognition.clear()
            await self.observer.capture.stop()
        }
        lock.withLock { orchestrator = nil }
        return RunResult(report: report, architecture: built.architecture, notes: notes, models: suite.describe())
    }

    public func deleteTraces() throws {
        try lock.withLock { traceStore }?.deleteAll()
        let url = SettingsStore.defaultDirectory.appendingPathComponent("traces.sqlite")
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        lock.withLock { traceStore = nil }
    }
}

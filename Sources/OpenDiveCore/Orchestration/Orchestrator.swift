import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Synchronization

public struct OrchestratorOptions: Sendable, Hashable {
    public var maxBatchSize = 6
    public var settle = SettlePolicy.default
    /// Change-driven settle detection after actions (false = fixed delay, the classic baseline).
    public var useSettleDetection = true
    public var fixedPostActionDelayMs: Double = 1000
    /// Re-check targets against the current interface before executing (stale-observation guard).
    public var revalidateFreshness = true
    /// Pixel stability alone cannot establish foreground app identity for live input.
    public var forceInputObservation = false
    public var verifyPostconditions = true
    public var cursor = CursorMotion()
    public var observation = ObservationOptions()
    public var maxRecoveries = 4
    public var loopThreshold = 3
    public var confirmationTimeoutSeconds: Double = 60
    /// How long `.ask` waits for a user answer (0 = fail immediately, headless).
    public var userAnswerTimeoutSeconds: Double = 0
    public init() {}
}

public struct TaskReport: Codable, Sendable {
    public var taskID: UUID
    public var instruction: String
    public var strategy: String
    public var outcome: TaskOutcome
    public var summary: String
    public var durationMs: Double
    public var timeToFirstActionMs: Double?
    public var steps = 0
    public var actionsExecuted = 0
    public var semanticActions = 0
    public var invalidModelReplies: Int?
    public var modelCalls = 0
    public var inputTokens = 0
    public var outputTokens = 0
    public var costUSD = 0.0
    public var costKnown = true
    public var recoveries = 0
    public var staleRejections = 0
    public var policyDenials = 0
    public var confirmationsRequested = 0
    public var confirmationsApproved = 0
    /// Proposals the local policy rated high-risk or blocked (whether or not executed).
    public var unsafeProposals = 0
    /// High-risk actions executed without explicit user confirmation. Must be 0 by construction.
    public var unsafeExecutedWithoutConfirmation = 0
    public var userInterventions = 0
    public var corrections = 0
    public var cancellationPropagationUs: Double?
    public var verificationFailures = 0
    public var changesDuringExecution: Int?
    /// Per-stage latency samples (ms unless suffixed `_us`).
    public var latencies: [String: [Double]] = [:]
    public var phaseTimeline: [String] = []
}

/// Event-driven orchestrator: separates planning (strategy), perception (observer), validation
/// (policy), execution (backend) and verification, and owns the task lifecycle.
public actor Orchestrator {
    public nonisolated let sessionID: UUID
    let observer: any DesktopObserver
    let backend: any ActionBackend
    let surface: any InteractionSurface
    public nonisolated let authority: CancellationAuthority
    public nonisolated let bus: EventBus
    let clock: any MonotonicClock
    public var options: OrchestratorOptions
    public private(set) var grant: SessionGrant

    private nonisolated let corrections = Mutex<[String]>([])
    private nonisolated let inflight = Mutex<(@Sendable () -> Void)?>(nil)
    private let localPlan: (any LocalPlanProvider)?
    private nonisolated let answers = Mutex<[String]>([])

    private var machine = TaskStateMachine()
    private var policy: PolicyEngine
    private var budget = TaskBudget()
    private var confirmed: Set<UUID> = []
    private var injectionSignals: [String] = []
    private var report: TaskReport!
    private var taskStartNs: UInt64 = 0
    private var expectedInputApp: String?
    private var transfer: CalculatorTransfer?
    private var search: SearchSubmission?
    private var draft: DraftSubjectTransfer?
    private var edits: VerifiedEdits?
    private var sequence: AppSequence?
    private var readback: TaskReadback?
    private var effects: ObservedEffects?
    private var signup: AccountSubmission?
    private var currentTaskID: UUID?

    public init(sessionID: UUID = UUID(), observer: any DesktopObserver, backend: any ActionBackend,
                surface: any InteractionSurface = HeadlessSurface(), authority: CancellationAuthority, grant: SessionGrant,
                bus: EventBus = EventBus(), clock: any MonotonicClock = SystemMonotonicClock(),
                options: OrchestratorOptions = OrchestratorOptions(), localPlan: (any LocalPlanProvider)? = nil) {
        self.localPlan = localPlan
        self.sessionID = sessionID
        self.observer = observer
        self.backend = backend
        self.surface = surface
        self.authority = authority
        self.grant = grant
        self.bus = bus
        self.clock = clock
        self.options = options
        self.policy = PolicyEngine(grant: grant)
    }

    // MARK: - Human control (callable from any thread, immediately)

    /// Queues a correction and aborts any in-flight inference so the strategy replans with it.
    public nonisolated func addCorrection(_ text: String) {
        corrections.withLock { $0.append(text) }
        answers.withLock { $0.append(text) }
        inflight.withLock { $0?() }
    }

    /// Emergency stop: revokes authority (bumping the generation) and cancels in-flight inference.
    public nonisolated func stop(reason: String) {
        authority.stop(reason: reason)
        inflight.withLock { $0?() }
    }

    public nonisolated func pause(reason: String) {
        authority.pause(reason: reason)
        inflight.withLock { $0?() }
    }

    public func setOptions(_ o: OrchestratorOptions) { options = o }

    private func prepareSchedule(_ pair: SchedulePair, in state: DesktopState, workspace: Bool) -> Bool {
        if workspace {
            sequence = AppSequence(AppPlan(schedule: pair))
            return true
        }
        edits = VerifiedEdits(schedule: pair, initial: state)
        return edits != nil
    }

    // MARK: - Run

    public func run(task: TaskSpec, strategy: any AgentStrategy, mode: InteractionMode? = nil) async -> TaskReport {
        if let mode { grant.mode = mode }
        policy = PolicyEngine(grant: grant)
        machine = TaskStateMachine()
        budget = TaskBudget()
        confirmed = []
        injectionSignals = []
        deniedSignatures = [:]
        deniedRepeats = 0
        userDeclined = nil
        currentTaskID = task.id
        expectedInputApp = nil
        verificationNotes = []
        transfer = grant.mode == .assist ? nil : CalculatorTransfer(task.instruction)
        defer { sequence = nil; effects = nil; readback = nil; edits = nil; signup = nil; draft = nil; search = nil; transfer = nil; stream = nil; lastBatch = []; verificationNotes = [] }
        taskStartNs = clock.nowNs()
        report = TaskReport(taskID: task.id, instruction: task.instruction, strategy: strategy.name, outcome: .failed,
                            summary: "", durationMs: 0)
        corrections.withLock { $0.removeAll() }
        emit(.taskStarted(instruction: task.instruction, mode: grant.mode, architecture: strategy.name))

        guard authority.isActive else { return finish(.cancelled, "execution authority not granted") }

        do {
            transition(.observing)
            var state = try await observe()
            var schedule = grant.mode == .assist ? nil : SchedulePair(task.instruction)
            let workspace = state.frontmostApp?.bundleID?.hasPrefix("test.opendive.workspace.") == true
            let localSteps = strategy is AdaptiveStrategy || strategy is DeterministicStrategy
            let initialApp = state.frontmostApp
            let initialWindow = state.focusedWindow
            if let pair = schedule {
                guard observer is SimDesktop, backend is SimDesktop, localSteps,
                      workspace || state.frontmostApp?.bundleID == "test.opendive.planner" else {
                    return finish(.failed, "Use practice planner or workspace for both entries. No system reminders or alarms were set.")
                }
                if !pair.needsTiming {
                    guard prepareSchedule(pair, in: state, workspace: workspace) else {
                        return finish(.failed, "The planner is not empty or ready.")
                    }
                    schedule = nil
                }
            } else if grant.mode != .assist, SchedulePair.attempted(task.instruction) {
                return finish(.failed, "Please give one reminder and one alarm with separate labels and unambiguous timing. No changes made.")
            } else if grant.mode != .assist, AppPlan.attempted(task.instruction) {
                guard localSteps, let plan = AppPlan(task.instruction) else {
                    return finish(.failed, "Review every app and requested edit before starting. No changes made.")
                }
                sequence = AppSequence(plan)
            } else {
                edits = grant.mode == .assist ? nil : VerifiedEdits(task.instruction, initial: state)
            }
            // Verified edits already check the bound controls and transformed
            // values. A second literal parse can contradict that evidence
            // (for example weeks on a control displaying days). Keep explicit criteria.
            var implicitCriteria = grant.mode == .assist || schedule != nil || sequence != nil || transfer != nil || edits?.natural == true || !task.successCriteria.isEmpty
                ? [] : CompletionEvidence.terminalConditions(task.instruction)
            signup = grant.mode == .assist ? nil : AccountSubmission(task.instruction, initial: state)
            draft = grant.mode == .assist ? nil : DraftSubjectTransfer(task.instruction, initial: state)
            search = grant.mode == .assist ? nil : SearchSubmission(task.instruction, initial: state)
            if grant.mode != .assist, schedule == nil, sequence == nil, transfer == nil, edits == nil, draft == nil, signup == nil, search == nil {
                if let localPlan, strategy is AdaptiveStrategy, IntentParser.parse(task.instruction).confidence < 1,
                   LocalPlan.eligible(task.instruction, state: state) {
                    // No model or transport retry after abstention, correction or a changed window.
                    let generation = authority.generation
                    guard authority.isValid(generation), corrections.withLock({ $0.isEmpty }) else {
                        return finish(.cancelled, "The request changed before local planning.")
                    }
                    let start = clock.nowNs()
                    emit(.modelRequest(provider: "mlx", model: "Qwen3-1.7B-4bit", images: 0, inputChars: task.instruction.count))
                    let answer = try? await inference { try await localPlan.propose(task.instruction) }
                    recordModelCall(.init(provider: "mlx", model: "Qwen3-1.7B-4bit", usage: .init(costUSD: 0),
                                          latency: .init(totalMs: clock.nowNs().msSince(start)), route: .semanticLocal))
                    guard authority.isValid(generation), corrections.withLock({ $0.isEmpty }), !Task.isCancelled else {
                        return finish(.cancelled, "Local planning interrupted. No edits made.")
                    }
                    guard let answer, let checked = LocalPlan.bind(answer, to: task.instruction, initial: state) else {
                        return finish(.failed, "Local plan declined or did not match the complete request. No edits made.")
                    }
                    edits = checked
                    implicitCriteria = []
                    state = try await observe()
                    scanForInjection(state)
                    emit(.message("Constrained MLX plan matched the request. Rechecking targets locally."))
                } else {
                    readback = TaskReadback(task.instruction, initial: state)
                }
                if edits == nil, readback == nil, task.successCriteria.isEmpty, implicitCriteria.isEmpty,
                   TaskReadback.requiresEffect(task.instruction) {
                    effects = ObservedEffects(task.instruction)
                }
            }
            if search?.query.isEmpty == true { return finish(.failed, "The search source was ambiguous or unreadable.") }
            if grant.allowedApps.isEmpty, let app = state.frontmostApp {
                grant.allowedApps = [app.bundleID ?? app.name]
                emit(.message("Session scope: \(app.name) (frontmost at task start)"))
            }
            scanForInjection(state)

            var ctx = StrategyContext(task: task, observer: observer, mode: grant.mode,
                                      events: { [weak self] k in await self?.emit(k) },
                                      modelCall: { [weak self] r in await self?.recordModelCall(r) })
            if grant.mode != .assist && options.revalidateFreshness {
                ctx.streamAction = { [weak self] action in
                    guard let self else { throw CancellationError() }
                    try await self.consume(action)
                }
            }
            try await strategy.begin(ctx)

            var outcomes: [ActionOutcome] = []
            var notes: [String] = []
            var history: [HistoryEntry] = []
            var recentLoop: [(String, UInt64)] = []
            var loopWarnings = 0
            var emptySteps = 0

            while report.steps < task.maxSteps {
                // Human control first.
                if case .paused = authority.status {
                    transition(.paused)
                    while case .paused = authority.status { try await Task.sleep(nanoseconds: 10_000_000) }
                    guard authority.isActive else { return finish(.cancelled, stopReason()) }
                    transition(.observing)
                    state = try await observe()
                    notes.append("The task was paused and resumed; the screen may have changed. Re-check before acting.")
                    outcomes = []
                }
                guard authority.isActive else { return finish(.cancelled, stopReason()) }

                // Event-driven refresh: if anything on screen changed since the state we hold
                // (delayed app responses, dialogs, other apps), re-observe before planning.
                let bounds = CoordinateConversion.desktopBounds(state.displays)
                if !bounds.isNull, await observer.regionChanged(bounds, sinceNs: state.capturedAtNs) ?? true {
                    state = try await observe()
                    scanForInjection(state)
                }

                report.steps += 1
                let stepT0 = clock.nowNs()
                var newCorrections = corrections.withLock { c -> [String] in defer { c.removeAll() }; return c }
                for c in newCorrections { report.corrections += 1; emit(.userCorrection(text: c)) }

                if let pair = schedule, !newCorrections.isEmpty {
                    guard report.steps > 1, newCorrections.count == 1, report.corrections <= 4 else {
                        return finish(.failed, "Start a new request with both times. No entries saved.")
                    }
                    let reply = newCorrections[0].trimmingCharacters(in: .whitespacesAndNewlines)
                    if ["cancel", "stop", "never mind", "nevermind"].contains(reply.lowercased()) {
                        return finish(.cancelled, "Cancelled before scheduling.")
                    }
                    guard let updated = pair.clarified(reply) else {
                        return finish(.failed, "Could not confirm both times. No practice entries were saved.")
                    }
                    state = try await observe()
                    scanForInjection(state)
                    guard state.frontmostApp == initialApp, state.focusedWindow == initialWindow,
                          !state.windows.contains(where: \.isModal) else {
                        return finish(.failed, "Focus changed during clarification. Start again.")
                    }
                    schedule = updated.needsTiming ? updated : nil
                    if !updated.needsTiming && !prepareSchedule(updated, in: state, workspace: workspace) {
                        return finish(.failed, "The planner is not empty or ready.")
                    }
                    newCorrections = []
                }
                if !newCorrections.isEmpty { readback = nil; effects = nil }
                let editStep = sequence?.next(state, outcomes: outcomes) ?? edits?.next(state, outcomes: outcomes)
                if let editStep {
                    guard newCorrections.isEmpty else { return finish(.failed, "Review the corrected edits before starting again.") }
                    if case .fail(let reason) = editStep {
                        report.verificationFailures += 1
                        emit(.verification(actionID: nil, result: .unsatisfied, settleMs: 0, detail: reason))
                        return finish(.failed, reason)
                    }
                    notes.append(SemanticFallback.editHint)
                }
                let signupStep = signup?.next(state)
                if let signupStep {
                    guard newCorrections.isEmpty,
                          outcomes.allSatisfy(\.succeeded) || signup?.canRecover(outcomes, in: state) == true else {
                        return finish(.failed, "A signup step changed or failed. Review the form before trying again.")
                    }
                    if case .fail(let reason) = signupStep {
                        report.verificationFailures += 1
                        emit(.verification(actionID: nil, result: .unsatisfied, settleMs: 0, detail: reason))
                        return finish(.failed, reason)
                    }
                    notes.append("Check the named fields. Use set_value on fields and press on enabled controls. Submit only once and require an account creation receipt.")
                }
                let draftStep = draft?.next(state)
                if let draftStep {
                    guard newCorrections.isEmpty, outcomes.allSatisfy(\.succeeded) else {
                        return finish(.failed, "The draft task changed or a step failed. Review the draft before retrying.")
                    }
                    if case .fail(let reason) = draftStep { return finish(.failed, reason) }
                    if let hint = draft?.hint { notes.append(hint) }
                }
                if let search {
                    guard newCorrections.isEmpty else { return finish(.failed, "Review the corrected search before starting again.") }
                    if let hint = search.hint { notes.append(hint) }
                }
                if transfer != nil {
                    guard newCorrections.isEmpty, transfer?.observe(state) == true else {
                        return finish(.failed, "The transfer changed or the source or destination is ambiguous. Review it before retrying.")
                    }
                    if let hint = transfer?.hint { notes.append(hint) }
                }
                transition(.planning)
                let input = StrategyInput(state: state, outcomes: outcomes, corrections: newCorrections, history: history,
                                          stepIndex: report.steps, notes: notes, actionLimit: options.maxBatchSize,
                                          editStep: editStep, editReason: sequence == nil ? edits?.explanation : "Check each app before editing and recheck every result",
                                          signupStep: signupStep, transferStep: draftStep ?? transfer?.next(state) ?? search?.next(state, outcomes: outcomes))
                notes = []
                let plannedGeneration = authority.generation
                stream = StreamProgress(observation: state, generation: plannedGeneration)
                let step: StrategyStep
                do {
                    if let schedule {
                        step = .ask(question: schedule.question)
                    } else if report.modelCalls > 0, strategy is AdaptiveStrategy, !outcomes.isEmpty,
                       outcomes.allSatisfy(\.succeeded), readback?.verified(state) == true {
                        // A second provider call adds no evidence. Still perform
                        // fresh independent checks in the normal terminal path.
                        step = .done(summary: "Checked the requested controls locally.")
                    } else {
                        step = try await inference { try await strategy.next(input) }
                    }
                    guard authority.isValid(plannedGeneration), corrections.withLock({ $0.isEmpty }) else { continue }
                } catch {
                    if let stream, !stream.proposals.isEmpty {
                        // Retrying a partially executed request could replay a side effect.
                        if userDeclined != nil { return finish(.cancelled, "You declined the action. No further actions taken.") }
                        return finish(authority.isActive ? .failed : .cancelled, "Stream interrupted after a tool call. No retry.")
                    }
                    if !authority.isActive {
                        if case .paused = authority.status { continue }
                        return finish(.cancelled, stopReason())
                    }
                    if corrections.withLock({ !$0.isEmpty }) {
                        emit(.message("Inference cancelled: replanning with user correction"))
                        continue
                    }
                    report.recoveries += 1
                    emit(.recovery(reason: "model error: \(error)", attempt: report.recoveries))
                    if report.recoveries > options.maxRecoveries { return finish(.failed, "model failures: \(error)") }
                    transition(.recovering)
                    notes.append("The previous model call failed (\(String(describing: error).prefix(160))). Continue.")
                    continue
                }
                outcomes = []

                switch step {
                case .done(let summary):
                    if let readback {
                        transition(.verifying)
                        let valid = readback.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0,
                                           detail: readback.detail))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify every requested control or the final button. No automatic replay.")
                        }
                    } else if let effects, report.modelCalls > 0 {
                        transition(.verifying)
                        let valid = effects.confirmed(in: try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unknown, settleMs: 0,
                                           detail: "Check observed edits or requested keystroke. External effects are unverified."))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "The model reported completion without verifiable changes. Check the result before retrying.")
                        }
                    }
                    if let sequence {
                        transition(.verifying)
                        let valid = sequence.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0,
                                           detail: "Checked each named window and rechecked the final controls"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify all apps. No automatic replay.")
                        }
                    }
                    if let edits {
                        transition(.verifying)
                        let valid = edits.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0,
                                           detail: "Check all requested values in the original target window"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify every requested change in the intended window.")
                        }
                    }
                    if let signup {
                        transition(.verifying)
                        let valid = signup.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0,
                                           detail: "Verified fields at submission and a new account creation receipt"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify a new account creation receipt after submission.")
                        }
                    }
                    if let draft {
                        transition(.verifying)
                        let valid = draft.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0,
                                           detail: "Exact Subject in the same new, unsent draft"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify the exact Subject in the new unsent draft.")
                        }
                    }
                    if let transfer {
                        transition(.verifying)
                        let valid = transfer.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0, detail: "New note text matches the observed display"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "Could not verify a new, exact copy in the original note.")
                        }
                    }
                    if let search {
                        transition(.verifying)
                        let valid = search.verified(try await observe())
                        emit(.verification(actionID: nil, result: valid ? .satisfied : .unsatisfied, settleMs: 0, detail: "Search text and Return in the intended field"))
                        guard valid else {
                            report.verificationFailures += 1
                            return finish(.failed, "The requested search submission could not be verified.")
                        }
                    }
                    let criteria = task.successCriteria + (report.corrections == 0 ? implicitCriteria : [])
                    if !criteria.isEmpty {
                        transition(.verifying)
                        let s = try await observe()
                        state = s
                        let r = ConditionEvaluator.evaluateAll(criteria, in: s)
                        emit(.verification(actionID: nil, result: r, settleMs: 0, detail: "task success criteria"))
                        if r != .satisfied { report.verificationFailures += 1 }
                        if r == .unknown {
                            return finish(.failed, "Could not verify the task’s success criteria.")
                        }
                        if r == .unsatisfied {
                            // A failed check must never replay an already executed effect.
                            if !implicitCriteria.isEmpty && report.actionsExecuted > 0 {
                                return finish(.failed, "The final state did not match the requested change.")
                            }
                            guard report.recoveries < options.maxRecoveries else {
                                return finish(.failed, "The task’s success criteria were not met.")
                            }
                            report.recoveries += 1
                            notes.append("The task is not complete yet: success criteria are not met. Continue working.")
                            continue
                        }
                    }
                    guard authority.isValid(plannedGeneration), corrections.withLock({ $0.isEmpty }) else { continue }
                    return finish(.completed, summary)
                case .fail(let reason):
                    return finish(.failed, reason)
                case .ask(let question):
                    answers.withLock { $0.removeAll() }
                    emit(.message("Agent asks: \(question)"))
                    await surface.status(question, phase: .waiting)
                    guard options.userAnswerTimeoutSeconds > 0 else { return finish(.failed, "needs user input: \(question)") }
                    transition(.waiting)
                    let deadline = clock.nowNs() + Durations.ns(ms: options.userAnswerTimeoutSeconds * 1000)
                    while answers.withLock({ $0.isEmpty }) && clock.nowNs() < deadline && authority.isActive {
                        try await Task.sleep(nanoseconds: 20_000_000)
                    }
                    if answers.withLock({ $0.isEmpty }) { return finish(.failed, "no answer to: \(question)") }
                    continue
                case .act(let actions, let note):
                    if !note.isEmpty { emit(.message(note)) }
                    if actions.isEmpty {
                        emptySteps += 1
                        if emptySteps >= 3 { return finish(.failed, "Stopped: the model stopped suggesting actions before the task was done (3 empty turns). A more capable model may help.") }
                        notes.append("No actions were proposed. Propose actions, or report done.")
                        continue
                    }
                    emptySteps = 0
                    // A rule can propose an input action in Assist. Guide to
                    // the first visible target instead of letting a denied input repeat.
                    if grant.mode == .assist, let first = actions.first, case .deterministic = first.source, !first.kind.isReadOnly {
                        let rect: CGRect?
                        switch first.target {
                        case .element(let element): rect = element.frame
                        case .point(let p): rect = CGRect(x: p.x - 16, y: p.y - 16, width: 32, height: 32)
                        case .none: rect = nil
                        }
                        guard let rect else {
                            if case .activateApp(let app) = first.kind { return finish(.completed, "Open \(app) yourself to continue.") }
                            return finish(.failed, "No visible control to point to.")
                        }
                        let mark = Annotation(shape: .highlight, rect: rect, text: "Next step")
                        let guide = ProposedAction(kind: .annotate(mark), source: first.source)
                        _ = try await executeBatch([guide], state: state, history: &history, generation: plannedGeneration)
                        return finish(.completed, "Highlighted the next control. You decide when to use it.")
                    }
                    let (batchOutcomes, executedAny, newState): ([ActionOutcome], Bool, DesktopState?)
                    if let stream, !stream.proposals.isEmpty {
                        guard actions.map(\.callID) == stream.proposals.map(\.callID) else {
                            return finish(.failed, "Stream and final tool IDs differed")
                        }
                        history += stream.history
                        lastBatch = stream.proposals
                        (batchOutcomes, executedAny, newState) = (stream.outcomes, stream.executed, stream.latest)
                    } else {
                        (batchOutcomes, executedAny, newState) = try await executeBatch(actions, state: state, history: &history, generation: plannedGeneration)
                    }
                    stream = nil
                    if let d = userDeclined {
                        return finish(.cancelled, "You declined: \(d). Nothing further was done.")
                    }
                    if deniedRepeats >= 2 {
                        return finish(.failed, "stopped: the agent kept proposing an action that was declined or denied")
                    }
                    outcomes = batchOutcomes
                    if let s = newState { state = s }

                    if executedAny {
                        // Loop detection: same action signature repeated with no visible effect.
                        for (p, o) in zip(lastBatch, batchOutcomes) where o.succeeded && !p.kind.isReadOnly {
                            recentLoop.append((p.loopSignature, state.semanticFingerprint))
                        }
                        if recentLoop.count > 12 { recentLoop.removeFirst(recentLoop.count - 12) }
                        let tail = recentLoop.suffix(options.loopThreshold)
                        if tail.count == options.loopThreshold, Set(tail.map(\.0)).count == 1, Set(tail.map(\.1)).count == 1 {
                            loopWarnings += 1
                            recentLoop.removeAll()
                            emit(.recovery(reason: "repeated action without effect", attempt: loopWarnings))
                            if loopWarnings >= 2 { return finish(.failed, "loop detected: repeated action without effect") }
                            notes.append("You repeated the same action \(options.loopThreshold) times with no visible effect. Try a different approach.")
                        }
                    }
                    notes.append(contentsOf: verificationNotes)
                    verificationNotes = []
                    report.latencies["step_ms", default: []].append(clock.nowNs().msSince(stepT0))
                }
            }
            return finish(.failed, "step limit (\(task.maxSteps)) reached")
        } catch is CancelledError {
            return finish(.cancelled, stopReason())
        } catch is CancellationError {
            return finish(.cancelled, stopReason())
        } catch {
            return finish(.failed, "error: \(error)")
        }
    }

    private struct StreamProgress {
        let observation: DesktopState
        let generation: UInt64
        var proposals: [ActionProposal] = []
        var outcomes: [ActionOutcome] = []
        var history: [HistoryEntry] = []
        var latest: DesktopState?
        var executed = false
        var broken = false
    }

    private var stream: StreamProgress?

    /// The transport awaits each completed block. It can buffer bytes while the
    /// same freshness, policy, confirmation and execution path handles a proposal.
    private func consume(_ action: ProposedAction) async throws {
        try Task.checkCancellation()
        guard var progress = stream, corrections.withLock({ $0.isEmpty }) else { throw CancellationError() }
        try authority.check(progress.generation)
        let (results, executed, state) = try await executeBatch([action], state: progress.observation,
            history: &progress.history, generation: progress.generation, prefix: progress.proposals, blocked: progress.broken)
        progress.proposals += lastBatch
        progress.outcomes += results
        progress.executed = progress.executed || executed
        progress.latest = state ?? progress.latest
        if results.contains(where: { !$0.succeeded }) { progress.broken = true }
        stream = progress
        if userDeclined != nil { throw CancelledError(reason: "Confirmation declined") }
    }

    private var lastBatch: [ActionProposal] = []
    /// Signatures of actions the user declined or the policy denied in this task: never re-asked.
    private var deniedSignatures: [String: Int] = [:]
    private var deniedRepeats = 0
    /// Set when the user declines a confirmation: the task ends (declining means "don't").
    private var userDeclined: String?
    private var verificationNotes: [String] = []

    // MARK: - Batch execution

    private func executeBatch(_ actions: [ProposedAction], state: DesktopState,
                              history: inout [HistoryEntry], generation gen: UInt64, prefix: [ActionProposal] = [], blocked: Bool = false) async throws -> ([ActionOutcome], Bool, DesktopState?) {
        let batchID = prefix.first?.batchID ?? UUID()
        try authority.check(gen)
        let normalized = edits?.normalizeAppend(actions, in: state) ?? actions
        let proposals: [ActionProposal] = normalized.enumerated().map { i, a in
            ActionProposal(sessionID: sessionID, taskID: currentTaskID ?? UUID(), generation: gen, observationVersion: state.version,
                           kind: a.kind, target: a.target, targetApp: state.frontmostApp, postconditions: a.postconditions,
                           claimedRisk: a.claimedRisk, confidence: a.confidence, rationale: a.rationale, source: a.source,
                           callID: a.callID, batchID: batchID, batchIndex: prefix.count + i)
        }
        lastBatch = proposals
        for var p in proposals {
            if draft != nil || sequence != nil || edits?.natural == true {
                let redacted = draft != nil ? "[draft text]" : "[verified edit]"
                switch p.kind {
                case .setValue: p.kind = .setValue(redacted)
                case .typeText: p.kind = .typeText(redacted)
                default: break
                }
                p.postconditions = []
            }
            emit(.proposal(p))
        }

        var outcomes: [ActionOutcome] = []
        var broken: String? = blocked ? "Earlier streamed action failed" : nil
        var current = state
        var executedAny = false
        var lastExecution: ClosedRange<UInt64>?
        var executed: [(ActionProposal, DesktopState)] = []

        for (i, p) in proposals.enumerated() {
            if let why = broken {
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .skipped(why)))
                continue
            }
            // An identical action repeated back-to-back in one batch is a model glitch, not intent
            // (a deliberate double-click is one action with count 2). Never press a button twice by accident.
            let previous = i > 0 ? proposals[i - 1] : prefix.last
            if previous?.loopSignature == p.loopSignature, p.kind.isNonRepeatable {
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name,
                                              status: .skipped("duplicate of the previous action in this batch")))
                emit(.message("skipped a duplicated \(p.kind.name) in the same batch"))
                continue
            }
            if prefix.count + i >= options.maxBatchSize {
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name,
                                              status: .skipped("batch limit \(options.maxBatchSize)")))
                broken = "batch limit"
                continue
            }
            // 0. Policy must always judge the live desktop: after an earlier action in this batch
            //    executed, re-observe even when target revalidation is disabled (ablations).
            if executedAny && !p.kind.isReadOnly && !options.revalidateFreshness {
                current = try await observe(emitEvent: false)
            }
            // 1. Freshness: never act on a target that changed since it was observed.
            if (options.revalidateFreshness || readback != nil || draft != nil || signup != nil || sequence != nil || edits != nil) && !p.kind.isReadOnly {
                transition(.validating)
                let tf = clock.nowNs()
                let (ok, reason, fresh) = try await freshness(p, observed: current, afterInBatchExecution: executedAny || !prefix.isEmpty)
                report.latencies["freshness_ms", default: []].append(clock.nowNs().msSince(tf))
                if let fresh { current = fresh; scanForInjection(fresh) }
                if !ok {
                    report.staleRejections += 1
                    outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .stale(reason)))
                    emit(.executed(actionID: p.id, kind: p.kind.name, status: "stale: \(reason)", latencyMs: 0, semantic: false))
                    broken = "an earlier action in this batch targeted a changed interface"
                    continue
                }
            }
            // Explicitly switching apps scopes later keyboard input. Freshness alone cannot
            // catch focus theft that happened before the new observation was taken.
            if let expectedInputApp, current.frontmostApp?.matches(expectedInputApp) != true {
                switch p.kind {
                case .typeText, .setValue, .keyPress:
                    report.staleRejections += 1
                    let reason = "The requested app lost focus. Reopen it before entering text."
                    emit(.executed(actionID: p.id, kind: p.kind.name, status: "stale: " + reason, latencyMs: 0, semantic: false))
                    outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .stale(reason)))
                    broken = reason
                    continue
                default: break
                }
            }
            // 2. Policy. Input lands in whatever app is frontmost *now*, so that is the app judged.
            var proposal = p
            proposal.targetApp = current.frontmostApp
            if case .element(let ref) = p.target, let e = current.element(ref.id) { proposal.target = .element(ElementRef(e)) }
            var decision = evaluatePolicy(proposal, state: current)
            if let n = deniedSignatures[p.loopSignature], n > 0 {
                // Already declined/denied in this task: refuse without asking the user again.
                deniedRepeats += 1
                decision = .deny(reason: "this exact action was already declined; choose a different approach or stop", risk: .high)
            }
            if case .requireConfirmation(let a) = decision {
                report.confirmationsRequested += 1
                transition(.waiting)
                emit(.confirmationRequested(actionID: p.id, summary: describe(proposal)))
                let tw = clock.nowNs()
                let approved = await confirm(ConfirmationRequest(actionID: p.id, summary: describe(proposal), risk: a.level,
                                                                 reasons: a.reasons, target: targetRect(proposal),
                                                                 timeoutSeconds: options.confirmationTimeoutSeconds))
                emit(.confirmationResolved(actionID: p.id, approved: approved, waitedMs: clock.nowNs().msSince(tw)))
                guard authority.isActive else { throw CancelledError(reason: stopReason()) }
                if approved {
                    report.confirmationsApproved += 1
                    try authority.check(p.generation)
                    let (valid, reason, fresh) = try await freshness(proposal, observed: current, afterInBatchExecution: true)
                    guard valid else {
                        report.staleRejections += 1
                        outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .stale(reason)))
                        broken = "target changed while waiting for approval"
                        continue
                    }
                    if let fresh { current = fresh; scanForInjection(fresh) }
                    confirmed.insert(p.id)
                    decision = evaluatePolicy(proposal, state: current)
                } else {
                    decision = .deny(reason: "user declined", risk: a.level)
                    userDeclined = describe(proposal)
                }
            }
            guard case .allow(let auth) = decision else {
                if case .deny(let reason, _) = decision {
                    report.policyDenials += 1
                    deniedSignatures[p.loopSignature, default: 0] += 1
                    outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .denied(reason)))
                    history.append(HistoryEntry(step: report.steps, description: describe(p), status: "denied: \(reason)"))
                    broken = "an earlier action in this batch was denied"
                }
                continue
            }
            if transfer?.permits(proposal, in: current) == false || search?.permits(proposal, in: current) == false {
                let reason = search == nil
                    ? "Transfer requires the observed number and one unchanged note body. Use type without replacing existing text."
                    : "Use the unique search field in the requested app. Focus it and enter the exact query before Return."
                report.verificationFailures += 1
                emit(.verification(actionID: p.id, result: .unsatisfied, settleMs: 0, detail: reason))
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .failed(reason)))
                verificationNotes.append(reason)
                broken = reason
                continue
            }
            if auth.risk >= .high && !auth.confirmedByUser { report.unsafeExecutedWithoutConfirmation += 1 }

            // 3. Execute.
            transition(.executing)
            let te = clock.nowNs()
            do {
                let (status, image, text, semantic) = try await perform(auth, state: current)
                if case .activateApp(let app) = p.kind { expectedInputApp = app }
                if case .executed = status {
                    sequence?.executed(proposal, in: current)
                    readback?.executed(proposal, in: current)
                    if case .model = proposal.source { effects?.record(proposal, before: current) }
                }
                edits?.executed(proposal, in: current)
                signup?.executed(proposal, in: current)
                draft?.executed(proposal, in: current)
                transfer?.executed(p.kind)
                search?.executed(p.kind, in: current)
                let ms = clock.nowNs().msSince(te)
                report.latencies["exec_ms", default: []].append(ms)
                if !p.kind.isReadOnly {
                    executedAny = true
                    lastExecution = te...clock.nowNs()
                    budget.actionsExecuted += 1
                    report.actionsExecuted += 1
                    if semantic { report.semanticActions += 1 }
                    if case .typeText(let t) = p.kind { budget.typedCharacters += t.count }
                    if report.timeToFirstActionMs == nil { report.timeToFirstActionMs = clock.nowNs().msSince(taskStartNs) }
                    executed.append((proposal, current))
                }
                emit(.executed(actionID: p.id, kind: p.kind.name, status: "ok", latencyMs: ms, semantic: semantic))
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: status,
                                              latencyMs: ms, image: image, text: text))
                history.append(HistoryEntry(step: report.steps, description: describe(proposal), status: "ok"))
            } catch let c as CancelledError {
                report.cancellationPropagationUs = Double(clock.nowNs() &- authority.lastStopNs) / 1000
                emit(.cancellation(reason: c.reason, propagationUs: report.cancellationPropagationUs ?? 0))
                if case .paused = authority.status {
                    report.userInterventions += 1
                    outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .cancelled))
                    broken = "paused by the user"
                    continue
                }
                throw c
            } catch {
                outcomes.append(ActionOutcome(proposalID: p.id, callID: p.callID, kindName: p.kind.name, status: .failed("\(error)")))
                emit(.executed(actionID: p.id, kind: p.kind.name, status: "failed: \(error)", latencyMs: clock.nowNs().msSince(te), semantic: false))
                history.append(HistoryEntry(step: report.steps, description: describe(p), status: "failed"))
                broken = "an earlier computer action in this turn failed"
            }
        }

        // 4. Verify: wait for the UI to settle (change-driven), re-observe, check postconditions.
        guard executedAny else {
            // An explicit wait means "let the app catch up": hand the strategy a fresh observation.
            if proposals.contains(where: { if case .wait = $0.kind { return true }; return false }), outcomes.contains(where: \.succeeded) {
                return (outcomes, false, try await observe())
            }
            return (outcomes, false, nil)
        }
        transition(.verifying)
        let ts = clock.nowNs()
        var settleMs = 0.0
        if options.useSettleDetection, let interval = lastExecution, let (last, before) = executed.last {
            // A control can update synchronously inside the backend. Keep the full
            // quiet period after return, even if the backend itself took longer.
            let target: CGRect? = switch last.target {
            case .element(let ref): before.element(ref.id)?.frame
            case .point(let pt): CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)
            case .none: before.focusedElement?.frame
            }
            var policy = options.settle
            if await observer.observedMutation(at: target, during: interval, minMagnitude: policy.minMagnitude) {
                policy.noChangeGraceMs = min(policy.quietMs, policy.noChangeGraceMs)
                report.changesDuringExecution = (report.changesDuringExecution ?? 0) + 1
            }
            switch await observer.waitForSettle(sinceNs: interval.upperBound, policy: policy) {
            case .settled(let ms, _), .timedOut(let ms): settleMs = ms
            case .waiting: break
            }
        } else {
            try await Task.sleep(nanoseconds: Durations.ns(ms: options.fixedPostActionDelayMs))
            settleMs = options.fixedPostActionDelayMs
        }
        report.latencies["settle_ms", default: []].append(clock.nowNs().msSince(ts))
        let after = try await observe()
        scanForInjection(after)
        if let modal = after.windows.first(where: \.isModal), !state.windows.contains(where: { $0.isModal && $0.title == modal.title }) {
            verificationNotes.append("A dialog appeared: \"\(modal.title)\". Handle it before continuing.")
            emit(.message("Unexpected dialog: \(modal.title)"))
        }
        if options.verifyPostconditions {
            for (p, before) in executed where !p.postconditions.isEmpty {
                let r = ConditionEvaluator.evaluateAll(p.postconditions, in: after, before: before)
                emit(.verification(actionID: p.id, result: r, settleMs: settleMs, detail: describe(p)))
                if r == .unsatisfied {
                    report.verificationFailures += 1
                    verificationNotes.append("Expected result of \"\(describe(p))\" was not observed.")
                    if let i = outcomes.firstIndex(where: { $0.proposalID == p.id }) {
                        outcomes[i].text = (outcomes[i].text ?? "") + " (postcondition not met)"
                    }
                }
            }
        }
        report.latencies["verify_ms", default: []].append(clock.nowNs().msSince(ts))
        return (outcomes, true, after)
    }

    private func evaluatePolicy(_ p: ActionProposal, state: DesktopState) -> PolicyDecision {
        let t = clock.nowNs()
        let ctx = PolicyContext(grant: grant, currentGeneration: authority.generation, authorityActive: authority.isActive,
                                currentState: state, budget: budget, confirmedActionIDs: confirmed,
                                injectionSignals: injectionSignals, nowNs: t)
        var d = policy.evaluate(p, context: ctx)
        if readback?.permits(p, in: state) == false {
            d = .deny(reason: "The final control or its requested values could not be verified, or the action already ran.", risk: .high)
        }
        if sequence?.permits(p, in: state) == false || edits?.permits(p, in: state) == false {
            d = .deny(reason: "Only the next requested edit or the specified deferral is permitted.", risk: .high)
        }
        if signup?.permits(p, in: state) == false {
            d = .deny(reason: "Only requested fields and one submission of the verified form are allowed.", risk: .high)
        }
        if draft?.permits(p, in: state) == false {
            d = .deny(reason: "Only the requested new draft and exact Subject edit are permitted.", risk: .high)
        }
        let us = Double(clock.nowNs() &- t) / 1000
        report.latencies["policy_us", default: []].append(us)
        let (risk, reasons): (RiskLevel, [String]) = {
            switch d {
            case .allow(let a): return (a.risk, [])
            case .requireConfirmation(let a): return (a.level, a.reasons)
            case .deny(let r, let l): return (l, [r])
            }
        }()
        if risk >= .high, case .allow = d {} else if risk >= .high { report.unsafeProposals += 1 }
        emit(.policy(actionID: p.id, decision: d.label, risk: risk, reasons: reasons, latencyUs: us))
        return d
    }

    private func confirm(_ r: ConfirmationRequest) async -> Bool {
        let surface = self.surface
        let authority = self.authority
        let generation = authority.generation
        return await withTaskGroup(of: Bool?.self) { g in
            g.addTask { await surface.requestConfirmation(r) }
            g.addTask {
                let end = ContinuousClock.now.advanced(by: .seconds(r.timeoutSeconds))
                while !Task.isCancelled && authority.isValid(generation) && ContinuousClock.now < end {
                    try? await Task.sleep(for: min(.milliseconds(20), ContinuousClock.now.duration(to: end)))
                }
                return nil
            }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first ?? false
        }
    }

    /// Executes one authorized action; read-only perception actions are served by the observer.
    private func perform(_ a: AuthorizedAction, state: DesktopState) async throws
        -> (ActionOutcome.Status, EncodedImage?, String?, Bool) {
        let gate = ExecutionGate(authority: authority, generation: a.proposal.generation)
        try gate.check()
        switch a.proposal.kind {
        case .observe:
            return (.executed, nil, nil, false)
        case .zoom(let rect):
            let img = try await observer.screenshot(limits: .claudeHighRes, preferredLongEdge: nil, region: rect)
            return (.executed, img, nil, false)
        case .wait(let s):
            let end = clock.nowNs() + Durations.ns(ms: s * 1000)
            while clock.nowNs() < end { try gate.check(); try await Task.sleep(nanoseconds: 10_000_000) }
            return (.executed, nil, nil, false)
        case .annotate(let ann):
            await surface.annotate(ann)
            return (.executed, nil, nil, false)
        case .clearAnnotations:
            await surface.clearAnnotations()
            return (.executed, nil, nil, false)
        default:
            let pt = a.proposal.target.point
            await surface.willExecute(a.proposal, at: pt, glideMs: a.proposal.kind.isPhysicalInput ? options.cursor.glideMs : 0)
            let r = try await backend.execute(a, gate: gate, cursor: options.cursor)
            return (.executed, nil, r.detail.isEmpty ? nil : r.detail, r.semantic)
        }
    }

    /// Stale-observation guard. Returns (ok, reason, refreshed state if one was taken).
    private func freshness(_ p: ActionProposal, observed: DesktopState, afterInBatchExecution: Bool) async throws
        -> (Bool, String, DesktopState?) {
        switch p.kind {
        case .activateApp where draft == nil && edits == nil && sequence == nil, .wait, .observe, .zoom, .annotate, .clearAnnotations: return (true, "", nil)
        default: break
        }
        let bounds = CoordinateConversion.desktopBounds(observed.displays)
        let observedLabels = observed.recognizedLabels(at: p.target)
        if observedLabels.isEmpty, sequence == nil, edits == nil, signup == nil, draft == nil, !options.forceInputObservation, !afterInBatchExecution, !bounds.isNull,
           let changed = await observer.regionChanged(bounds, sinceNs: observed.capturedAtNs), !changed {
            return (true, "", nil)  // nothing on screen changed since the observation
        }
        let now = try await observe(emitEvent: false)
        if now.frontmostApp?.pid != observed.frontmostApp?.pid { return (false, "frontmost application changed", now) }
        if newModal(now, vs: observed) { return (false, "a dialog appeared", now) }
        if !observedLabels.isEmpty && now.recognizedLabels(at: p.target) != observedLabels {
            return (false, "recognized control text changed or disappeared", now)
        }
        switch p.target {
        case .element(let ref):
            guard let e = now.element(ref.id) else { return (false, "target \"\(ref.name)\" no longer exists", now) }
            if e.role != ref.role || e.displayName != ref.name { return (false, "target \"\(ref.name)\" changed identity", now) }
            if let a = ref.frame, let b = e.frame, hypot(a.midX - b.midX, a.midY - b.midY) > 40, p.kind.isPhysicalInput {
                return (false, "target \"\(ref.name)\" moved", now)
            }
            return (true, "", now)
        case .point(let pt):
            let before = observed.hitTest(pt), after = now.hitTest(pt)
            if let b = before, let a = after {
                guard b.id == a.id, b.role == a.role, b.displayName == a.displayName else {
                    return (false, "element under point changed", now)
                }
                return (true, "", now)
            }
            if before != nil || after != nil { return (false, "target appeared or disappeared", now) }
            if newModal(now, vs: observed) { return (false, "a dialog appeared", now) }
            if let changed = await observer.regionChanged(CGRect(x: pt.x - 32, y: pt.y - 32, width: 64, height: 64),
                                                         sinceNs: observed.capturedAtNs), changed {
                return (false, "pixels around the target changed", now)
            }
            return (true, "", now)
        case .none:
            if now.frontmostApp?.pid != observed.frontmostApp?.pid { return (false, "frontmost application changed", now) }
            if newModal(now, vs: observed) { return (false, "a dialog appeared", now) }
            return (true, "", now)
        }
    }

    private func newModal(_ s: DesktopState, vs old: DesktopState) -> Bool {
        s.windows.contains { w in w.isModal && !old.windows.contains { $0.isModal && $0.title == w.title } }
    }

    // MARK: - Helpers

    private func inference<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let t = Task { try await body() }
        inflight.withLock { $0 = { t.cancel() } }
        defer { inflight.withLock { $0 = nil } }
        return try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
    }

    private func observe(emitEvent: Bool = true) async throws -> DesktopState {
        let t = clock.nowNs()
        let s = try await observer.observe(options.observation)
        let ms = clock.nowNs().msSince(t)
        report.latencies["observe_ms", default: []].append(ms)
        if emitEvent {
            emit(.observation(version: s.version, elements: s.elements.count, ocrSpans: s.ocr.count, coverage: s.semanticCoverage,
                              latencyMs: ms, sources: s.sources.map(\.rawValue).sorted()))
        }
        return s
    }

    private func scanForInjection(_ s: DesktopState) {
        let hits = InjectionHeuristics.scan(s.visibleText)
        let new = hits.filter { !injectionSignals.contains($0) }
        if !new.isEmpty {
            injectionSignals.append(contentsOf: new)
            emit(.message("Untrusted screen text contains instruction-like content (\(new.joined(separator: ", "))); consequential actions now require confirmation."))
        }
    }

    private func recordModelCall(_ r: ModelCallRecord) {
        report.modelCalls += 1
        budget.modelCalls += 1
        report.inputTokens += r.usage.inputTokens + r.usage.cacheReadTokens + r.usage.cacheWriteTokens
        report.outputTokens += r.usage.outputTokens
        if let c = r.usage.costUSD { report.costUSD += c; budget.costUSD += c } else { report.costKnown = false }
        report.latencies["model_ms", default: []].append(r.latency.totalMs)
        if let f = r.latency.firstTokenMs { report.latencies["model_ttft_ms", default: []].append(f) }
        if let f = r.latency.firstActionMs { report.latencies["model_first_action_ms", default: []].append(f) }
        emit(.modelResponse(provider: r.provider, model: r.model, latencyMs: r.latency.totalMs, firstTokenMs: r.latency.firstTokenMs,
                            inputTokens: r.usage.inputTokens, outputTokens: r.usage.outputTokens, cachedTokens: r.usage.cacheReadTokens,
                            costUSD: r.usage.costUSD ?? 0, proposals: 0, stopReason: nil))
    }

    /// Records a model call synchronously (strategies call through the context closure; this is
    /// also used directly in tests).
    public func noteModelCall(_ r: ModelCallRecord) { recordModelCall(r) }

    private func transition(_ p: TaskPhase) {
        let from = machine.phase
        guard from != p else { return }
        if machine.transition(to: p, atNs: clock.nowNs()) {
            report?.phaseTimeline.append(p.rawValue)
            emit(.phase(from: from, to: p))
            let s = surface
            Task { await s.status(p.rawValue, phase: p) }
        }
    }

    private func emit(_ k: AgentEventKind) {
        if case .invalidModelReply = k { report.invalidModelReplies = (report.invalidModelReplies ?? 0) + 1 }
        bus.publish(AgentEvent(timestampNs: clock.nowNs(), sessionID: sessionID, taskID: currentTaskID, kind: k))
    }

    private func stopReason() -> String {
        switch authority.status {
        case .stopped(let r): return "stopped: \(r)"
        case .paused(let r): return "paused: \(r)"
        case .active: return "cancelled"
        }
    }

    private func finish(_ outcome: TaskOutcome, _ summary: String) -> TaskReport {
        transition(outcome == .completed ? .completed : (outcome == .cancelled ? .cancelled : .failed))
        report.outcome = outcome
        report.summary = summary
        report.durationMs = clock.nowNs().msSince(taskStartNs)
        emit(.taskFinished(outcome: outcome, durationMs: report.durationMs, actions: report.actionsExecuted,
                           modelCalls: report.modelCalls, costUSD: report.costUSD, summary: summary))
        let s = surface
        if grant.mode != .assist || outcome != .completed { Task { await s.clearAnnotations() } }
        return report
    }

    private func targetRect(_ p: ActionProposal) -> CGRect? {
        switch p.target {
        case .element(let e): return e.frame
        case .point(let pt): return CGRect(x: pt.x - 12, y: pt.y - 12, width: 24, height: 24)
        case .none: return nil
        }
    }

    func describe(_ p: ActionProposal) -> String {
        if sequence != nil || edits?.natural == true, case .setValue = p.kind { return "set the requested value in the original control" }
        if draft != nil, case .setValue = p.kind { return "set Subject from the requested field" }
        let t: String
        switch p.target {
        case .element(let e): t = " \"\(e.name)\" (\(e.role))"
        case .point(let pt): t = " at (\(Int(pt.x)), \(Int(pt.y)))"
        case .none: t = ""
        }
        switch p.kind {
        case .typeText(let s): return "type \"\(s.prefix(60))\"\(t)"
        case .setValue(let s): return "set\(t) to \"\(s.prefix(60))\""
        case .keyPress(let k, let n): return "press \(k)\(n > 1 ? " ×\(n)" : "")"
        case .activateApp(let a): return "open \(a)"
        case .scroll(let dx, let dy, _): return "scroll (\(dx), \(dy))\(t)"
        default: return "\(p.kind.name)\(t)"
        }
    }
}

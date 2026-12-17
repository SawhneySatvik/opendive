import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// MARK: - Architecture C: planner / executor

/// A stronger model plans once (and on failure, replans); each step is executed deterministically
/// when the rule-based grounder can, otherwise by a cheaper executor model scoped to that step.
public final class PlannerExecutorStrategy: AgentStrategy, @unchecked Sendable {
    public let name: String
    let planner: any StructuredModel
    let executor: StructuredAgentStrategy?
    private var ctx: StrategyContext?
    private var steps: [(instruction: String, success: String)] = []
    private var index = 0
    private var attempts = 0
    private var replans = 0
    private var mode: Mode = .idle
    private var apps: [String] = []
    private let lock = NSLock()
    public var maxReplans = 2

    enum Mode { case idle, deterministic, executor, dismissing }

    public init(planner: any StructuredModel, executor: StructuredAgentStrategy?) {
        self.planner = planner
        self.executor = executor
        self.name = "planner-executor(\(planner.descriptor.model) → \(executor?.model.descriptor.model ?? "rules only"))"
    }

    public func begin(_ ctx: StrategyContext) async throws {
        let a = await ctx.observer.knownApps()
        lock.withLock { self.ctx = ctx; apps = a; steps = []; index = 0; attempts = 0; replans = 0; mode = .idle }
        try await executor?.begin(ctx)
    }

    func plan(_ input: StrategyInput, failure: String?) async throws {
        guard let ctx = lock.withLock({ ctx }) else { return }
        var text = "TASK (from the user): \(ctx.task.instruction)\n"
        for c in input.corrections { text += "USER CORRECTION: \(c)\n" }
        if let f = failure { text += "\nThe previous plan failed: \(StateRenderer.untrusted(f))\nActions so far:\n\(StateRenderer.history(input.history))\nPlan the REMAINING steps only.\n" }
        text += "\nCurrent screen:\n" + StateRenderer.render(input.state, maxElements: 80)
        await ctx.events(.modelRequest(provider: planner.descriptor.provider, model: planner.descriptor.model, images: 0, inputChars: text.count))
        let r = try await planner.generate(StructuredRequest(system: Prompts.plannerSystem, messages: [ChatMessage(role: .user, text: text)],
                                                             schemaName: "plan", schema: Prompts.planSchema, maxTokens: 1500))
        await ctx.modelCall(ModelCallRecord(provider: planner.descriptor.provider, model: planner.descriptor.model, usage: r.usage,
                                      latency: r.latency, route: planner.descriptor.isLocal ? .semanticLocal : .semanticRemote))
        let parsed = (r.value["steps"]?.arrayValue ?? []).compactMap { s -> (String, String)? in
            guard let i = s["instruction"]?.stringValue else { return nil }
            return (i, s["success"]?.stringValue ?? "")
        }
        guard !parsed.isEmpty else { throw ProviderError.invalidResponse("planner returned no steps") }
        lock.withLock { steps = parsed; index = 0; attempts = 0; mode = .idle }
        await ctx.events(.message("Plan: " + parsed.enumerated().map { "\($0.offset + 1). \($0.element.0)" }.joined(separator: "  ")))
    }

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        if lock.withLock({ steps.isEmpty }) || !input.corrections.isEmpty {
            try await plan(input, failure: input.corrections.isEmpty ? nil : "user corrected: \(input.corrections.joined(separator: "; "))")
        }
        // Advance after a deterministic step succeeded.
        let (curMode, failed) = lock.withLock { (mode, input.outcomes.contains { !$0.succeeded }) }
        if curMode == .dismissing { lock.withLock { mode = .idle } }
        if curMode == .deterministic {
            if failed { lock.withLock { attempts += 1 } } else { lock.withLock { index += 1; attempts = 0; mode = .idle } }
        }
        while true {
            let (i, count, att) = lock.withLock { (index, steps.count, attempts) }
            if i >= count { return .done(summary: "completed \(count) planned step(s)") }
            if att >= 2 {
                guard lock.withLock({ replans < maxReplans }) else { return .fail(reason: "step \(i + 1) failed repeatedly") }
                lock.withLock { replans += 1 }
                try await plan(input, failure: "step \(i + 1) \"\(lock.withLock { steps[i].instruction })\" failed")
                continue
            }
            let instr = lock.withLock { steps[i].instruction }
            // Deterministic first (with the same unexpected-dialog rule as the rules-only strategy).
            if lock.withLock({ mode }) != .executor, let clause = IntentParser.parseClause(instr), clause.count == 1,
               let g = DeterministicGrounder.ground(clause[0], state: input.state, knownApps: lock.withLock { apps }) {
                if g.actions.isEmpty { lock.withLock { index += 1 }; continue }
                if let d = DeterministicStrategy.dismissal(blocking: g.actions, in: input.state) {
                    lock.withLock { mode = .dismissing }
                    return .act([d], note: "dismiss unexpected dialog before step \(i + 1)")
                }
                lock.withLock { mode = .deterministic }
                return .act(g.actions, note: "step \(i + 1)/\(count) by rules: \(instr)")
            }
            guard let executor else {
                lock.withLock { attempts += 1 }
                if lock.withLock({ attempts }) >= 2 { continue }
                return .act([], note: "no executor model for step: \(instr)")
            }
            lock.withLock { mode = .executor }
            executor.setSubgoal(instr)
            let r = try await executor.next(input)
            switch r {
            case .done:
                lock.withLock { index += 1; attempts = 0; mode = .idle }
                continue
            case .fail(let why):
                lock.withLock { attempts = 2 }
                _ = why
                continue
            default:
                return r
            }
        }
    }
}

// MARK: - Architecture E: adaptive hybrid

/// Routes every step through `AdaptiveRouter` among rules, local/remote semantic models and
/// local/remote visual models, and feeds outcomes back into the router's reliability statistics.
public final class AdaptiveStrategy: AgentStrategy, @unchecked Sendable {
    public let name = "adaptive"
    let router: AdaptiveRouter
    private let strategies: [ExecutionRoute: any AgentStrategy]
    private let assigned: [TaskModelOption]
    private let alternatives: [TaskModelOption]
    private let routing: TaskRoutingSettings
    // Protected by lock, reset at task boundaries. Never split a conversation between models.
    private var choices: [ExecutionRoute: TaskModelChoice] = [:]
    private var taskFamily: TaskFamily?
    let localOnly: Bool
    let budgetUSD: Double
    private var ctx: StrategyContext?
    private var parsed: ParsedInstruction?
    private var intentIndex = 0
    private var escalated = false
    // The orchestrator re-observes after each gated wait. Keep only identity, never an action.
    private struct PendingButton {
        let id: ElementID
        let app: AppIdentity
        let window: WindowSnapshot
        var waits: Int
    }
    private var pendingButton: PendingButton?
    private var lastRoute: ExecutionRoute?
    private var lastApp: String?
    private var lastPrice: Double?
    private var spentUSD = 0.0
    private var lastStepStartNs: UInt64 = 0
    private var lastLatencyMs = 0.0
    private var apps: [String] = []
    private var begun: Set<ExecutionRoute> = []
    private let clock = SystemMonotonicClock()
    private let lock = NSLock()

    public init(router: AdaptiveRouter, strategies: [ExecutionRoute: any AgentStrategy], localOnly: Bool, budgetUSD: Double) {
        self.router = router
        self.strategies = strategies
        assigned = []
        alternatives = []
        routing = TaskRoutingSettings()
        self.localOnly = localOnly
        self.budgetUSD = budgetUSD
    }

    init(router: AdaptiveRouter, assigned: [TaskModelOption], alternatives: [TaskModelOption],
         routing: TaskRoutingSettings, localOnly: Bool, budgetUSD: Double) {
        self.router = router
        self.assigned = assigned
        self.alternatives = alternatives
        self.routing = routing
        strategies = Dictionary(uniqueKeysWithValues: assigned.map { ($0.profile.route, $0.strategy) })
        self.localOnly = localOnly
        self.budgetUSD = budgetUSD
    }

    public func begin(_ ctx: StrategyContext) async throws {
        let p = IntentParser.parse(ctx.task.instruction)
        let a = !strategies.isEmpty && p.needsAppNames ? await ctx.observer.knownApps() : []
        var tracked = ctx
        // Observe the same usage as the orchestrator. The provider's spend guard still
        // enforces ledger limits. Never teach the router that an unpriced response was free.
        tracked.modelCall = { [weak self] call in
            self?.recordPrice(call.usage.costUSD)
            await ctx.modelCall(call)
        }
        lock.withLock {
            choices = [:]; taskFamily = nil
            self.ctx = tracked; apps = a; parsed = p; intentIndex = 0; escalated = false
            lastRoute = nil; lastApp = nil; lastPrice = nil; spentUSD = 0; begun = []; pendingButton = nil
        }
        if strategies.isEmpty { try await rulesOnly.begin(ctx) }
    }

    private func recordPrice(_ price: Double?) {
        let (route, app) = lock.withLock { (lastRoute, lastApp) }
        guard let route, route == .semanticRemote || route == .visualRemote else { return }
        let measured = price.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let charged = measured ?? router.estimatedStepCost(for: route, app: app)
        lock.withLock { lastPrice = measured; spentUSD += charged }
    }

    private func startStep(_ route: ExecutionRoute, app: String?) {
        lock.withLock {
            lastRoute = route; lastApp = app; lastStepStartNs = clock.nowNs()
            lastPrice = route == .semanticRemote || route == .visualRemote ? nil : 0
        }
    }

    /// With no model routes configured the router has nothing to escalate to: behave exactly
    /// like the rules strategy (including its retry-waits for UI that appears late).
    private let rulesOnly = DeterministicStrategy()

    /// An explicitly named button may be waiting for validation or a slow app response.
    /// A wait must neither advance the instruction nor teach the router that the click succeeded.
    private func waitForButton(_ step: IntentStep, input: StrategyInput, grounding: GroundingResult?) -> StrategyStep? {
        guard case .activate(let target, .left, 1) = step else { return nil }
        let state = input.state
        let previous = lock.withLock { pendingButton }
        let named = state.elements.filter {
            $0.role == "AXButton" && !$0.isSecure && $0.displayName.caseInsensitiveCompare(target) == .orderedSame
        }
        guard previous != nil || named.contains(where: { !$0.isEnabled }) else { return nil }
        // A Save As dialog may intentionally sit above a disabled Save in the editor.
        // Only the focused window can supply the target, and a pending wait cannot move to it.
        let matches = named.filter { button in
            guard let index = button.window, state.windows.indices.contains(index) else { return false }
            return state.windows[index] == state.focusedWindow
        }
        guard let app = state.frontmostApp, let window = state.focusedWindow,
              matches.count == 1, let button = matches.first, button.pid == app.pid,
              let frame = button.frame, !frame.isEmpty else {
            return .fail(reason: "The requested button is no longer unambiguous in the active window.")
        }
        if let previous {
            guard previous.app == app, previous.window == window, previous.id == button.id,
                  input.outcomes.count == 1, input.outcomes.first?.succeeded == true else {
                return .fail(reason: "The target changed or the wait was interrupted.")
            }
        }
        if button.isEnabled {
            guard case .element(let ref) = grounding?.actions.first?.target, ref.id == button.id else {
                return .fail(reason: "Could not verify the button after waiting.")
            }
            lock.withLock { pendingButton = nil }
            return nil
        }
        let waits = previous?.waits ?? 0
        guard waits < 2 else { return .fail(reason: "The button is still disabled. Check the form or try again.") }
        lock.withLock {
            pendingButton = PendingButton(id: button.id, app: app, window: window, waits: waits + 1)
            lastRoute = nil
        }
        let wait = ProposedAction(kind: .wait(seconds: waits == 0 ? 0.15 : 0.45), source: .deterministic(rule: "wait-for-button"))
        return .act([wait], note: "Waiting for the button to become available (\(waits + 1)/2)")
    }

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        guard let ctx = lock.withLock({ ctx }) else { throw ProviderError.invalidResponse("not started") }
        let start = clock.nowNs()
        let instruction = ctx.task.instruction
        let state = input.state
        let risk: RiskLevel = RiskClassifier.sensitiveApps.contains(state.frontmostApp?.bundleID ?? "") ? .blocked
            : RiskClassifier.consequentialMatch(instruction) == nil ? .low : .high
        let family = lock.withLock { () -> TaskFamily in
            if let taskFamily { return taskFamily }
            let family = TaskFamily.classify(instruction, in: state)
            taskFamily = family
            for model in assigned {
                let choice = TaskModelRouter.select(model, alternatives: alternatives, settings: routing,
                                                     family: family, risk: risk, budget: budgetUSD, localOnly: localOnly)
                choices[model.profile.route] = choice
                router.updateProfile(choice.selected.profile)
            }
            return family
        }
        func reportRule(_ reason: String) async {
            let features = RoutingFeatures(appBundle: state.frontmostApp?.bundleID, intentConfidence: 1,
                semanticCoverage: state.semanticCoverage, elementCount: state.elements.count, risk: risk,
                localOnly: localOnly, remainingBudgetUSD: max(0, budgetUSD - lock.withLock { spentUSD }))
            await ctx.events(.routing(RoutingDecision(chosen: .deterministic, candidates: [], features: features,
                explanation: "\(family.rawValue) · rules · \(reason)", manualOverride: false, decisionLatencyUs: Double(clock.nowNs() &- start) / 1000, family: family)))
        }
        if let step = input.editStep {
            await reportRule(input.editReason ?? "verify requested edits")
            return step
        }
        if let step = input.signupStep {
            await reportRule("explicit signup with verified fields and receipt")
            return step
        }
        if let step = input.transferStep {
            await reportRule("scoped transfer with exact readback")
            return step
        }
        if strategies.isEmpty {
            await reportRule("no eligible models")
            return try await rulesOnly.next(input)
        }
        if risk == .blocked { return .fail(reason: "The frontmost app is protected.") }
        func strategy(_ route: ExecutionRoute) -> (any AgentStrategy)? {
            lock.withLock { choices[route]?.selected.strategy ?? strategies[route] }
        }
        // Learn from the previous step.
        let (previousRoute, origin, latency, price, remaining) = lock.withLock {
            (lastRoute, lastApp, lastLatencyMs, lastPrice, max(0, budgetUSD - spentUSD))
        }
        if let r = previousRoute {
            let ok = !input.outcomes.isEmpty && input.outcomes.allSatisfy(\.succeeded) && !input.notes.contains { $0.contains("not observed") }
            router.record(route: r, app: origin, success: ok, latencyMs: latency, costUSD: price)
            if r == .deterministic {
                lock.withLock { if ok { intentIndex += 1 } else { escalated = true } }
            }
        }
        if !input.corrections.isEmpty { lock.withLock { escalated = true } }

        // Sticky escalation: once a model route owns the task, keep it while it is succeeding, so
        // a model's conversation state is not split across routes.
        if let r = previousRoute, r != .deterministic, let s = strategy(r) {
            let ok = input.outcomes.allSatisfy(\.succeeded)
            if ok {
                let app = input.state.frontmostApp?.bundleID
                guard router.estimatedStepCost(for: r, app: app) <= remaining else {
                    return .fail(reason: "The next model step would exceed the remaining estimated budget.")
                }
                startStep(r, app: app)
                defer { lock.withLock { lastLatencyMs = clock.nowNs().msSince(lastStepStartNs) } }
                return try await s.next(input)
            }
        }

        // Deterministic candidate for the next parsed step.
        var grounding: GroundingResult?
        let (p, idx, esc) = lock.withLock { (parsed, intentIndex, escalated) }
        if !esc, let p, p.steps.indices.contains(idx), case .setField(let name, _) = p.steps[idx],
           state.elements.filter({ $0.isEditableText && $0.displayName.caseInsensitiveCompare(name) == .orderedSame }).count > 1 {
            await reportRule("duplicate field labels")
            return .ask(question: "More than one field matches. Which one should I edit?")
        }
        if let p, p.confidence == 1, !esc {
            if idx >= p.steps.count { return .done(summary: "completed \(p.steps.count) step(s) by rules") }
            if case .stop = p.steps[idx] { return .done(summary: "stopped by instruction") }
            grounding = DeterministicGrounder.ground(p.steps[idx], state: input.state, knownApps: lock.withLock { apps })
            if let result = waitForButton(p.steps[idx], input: input, grounding: grounding) {
                await reportRule("recheck the same named control")
                return result
            }
            if let g = grounding, g.actions.isEmpty {  // already satisfied
                lock.withLock { intentIndex += 1; lastRoute = nil }
                return .act([], note: "step already satisfied")
            }
        }
        let features = RoutingFeatures(appBundle: input.state.frontmostApp?.bundleID, intentConfidence: grounding?.confidence ?? 0,
                                       semanticCoverage: input.state.semanticCoverage, elementCount: input.state.elements.count,
                                       estimatedSteps: max(1, p?.clauses.count ?? 1), risk: risk, localOnly: localOnly,
                                       remainingBudgetUSD: remaining, hardwareLoad: 0)
        var decision = router.decide(features)
        decision.family = family
        let detail: String
        if decision.chosen == .deterministic { detail = "parsed command and matched target" }
        else if let route = decision.chosen, let choice = lock.withLock({ choices[route] }) {
            decision.model = choice.selected.ref
            detail = choice.explanation
        }
        else { detail = "route availability" }
        decision.explanation = "\(family.rawValue) · \(detail) · \(decision.explanation)"
        decision.decisionLatencyUs = Double(clock.nowNs() &- start) / 1000
        await ctx.events(.routing(decision))
        guard let route = decision.chosen else {
            if strategies.isEmpty, let p, p.confidence < 1 {
                return .fail(reason: RuleHelp.notUnderstood(p))
            }
            return .fail(reason: RuleHelp.noRoute(decision))
        }
        startStep(route, app: features.appBundle)
        defer { lock.withLock { lastLatencyMs = clock.nowNs().msSince(lastStepStartNs) } }

        if route == .deterministic, let g = grounding {
            return .act(g.actions, note: "route=deterministic: \(g.note)")
        }
        guard let s = strategy(route) else { return .fail(reason: "route \(route.rawValue) has no strategy configured") }
        lock.withLock { escalated = true }
        if !lock.withLock({ begun.contains(route) }) {
            try await s.begin(ctx)
            lock.withLock { _ = begun.insert(route) }
        }
        return try await s.next(input)
    }
}

// MARK: - Voice: speculative interpretation of partial speech

/// Consumes partial and final transcripts. Detects stop commands on *partial* results (the fastest
/// possible stop path) and prepares speculative, reversible interpretations while the user speaks.
public struct IntentSpeculator: Sendable {
    public enum Signal: Sendable, Hashable {
        case stop(String)
        /// Stable partial parse: safe to prefetch (observe, ground) — never to execute consequential actions.
        case speculate(ParsedInstruction)
        case final(String)
        case none
    }

    public var stabilityRequired = 2
    private var lastPartial = ""
    private var stableCount = 0
    private var lastParse: ParsedInstruction?

    public static let stopPhrases: [String] = ["stop", "stop stop", "cancel", "abort", "halt", "wait stop", "stop it", "never mind", "nevermind", "pause"]

    public init() {}

    public mutating func ingest(partial text: String) -> Signal {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = t.split(separator: " ")
        // Stop words win immediately, even mid-utterance ("no no stop").
        if let last = words.suffix(2).joined(separator: " ").nilIfEmpty,
           Self.stopPhrases.contains(where: { last == $0 || last.hasSuffix(" " + $0) || String(words.last ?? "") == $0 }) {
            return .stop(t)
        }
        if t == lastPartial { stableCount += 1 } else { stableCount = 0; lastPartial = t }
        let p = IntentParser.parse(text)
        guard p.confidence == 1 else { return .none }
        if p == lastParse { stableCount += 1 }
        lastParse = p
        return stableCount >= stabilityRequired - 1 ? .speculate(p) : .none
    }

    public mutating func ingest(final text: String) -> Signal {
        defer { lastPartial = ""; stableCount = 0; lastParse = nil }
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if Self.stopPhrases.contains(t) { return .stop(t) }
        return .final(text)
    }

    /// Steps that may run speculatively before the utterance ends: reversible and low risk.
    public static func isSpeculativelyExecutable(_ s: IntentStep) -> Bool {
        switch s {
        case .openApp, .scroll, .wait: return true
        default: return false
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// User-facing explanation when rules alone cannot handle an instruction.
public enum RuleHelp {
    /// Plain-language reason when every route was ruled out (the technical detail stays in the
    /// routing event, visible in the inspector).
    public static func noRoute(_ d: RoutingDecision) -> String {
        let reasons = d.candidates.flatMap(\.reasons)
        let modelsTried = d.candidates.contains { $0.route != .deterministic && $0.reasons.contains { $0.contains("below floor") } }
        if modelsTried {
            return "Stopped: the available model kept failing at this step, so it's no longer trusted to continue. "
                + "Try a more capable model in Settings › Models, or break the task into simpler commands."
        }
        if reasons.contains(where: { $0.contains("budget") }) {
            return "Stopped: the spending limit leaves no budget for a model. Raise it in Settings › Models › Budget, or use a local model."
        }
        if reasons.contains(where: { $0.contains("local-only") }) && !d.candidates.contains(where: { $0.feasible }) {
            return "Stopped: Local-only mode is on and no local model can handle this step. Add a local model in Settings › Models."
        }
        return "Stopped: no available route can handle this step (\(d.explanation))."
    }

    public static func notUnderstood(_ p: ParsedInstruction) -> String {
        let what = p.unparsedClauses.map { "“\($0)”" }.joined(separator: ", ")
        return "Without a model I can only follow simple commands, and I didn't understand \(what.isEmpty ? "that" : what). "
            + "Add a model in Settings › Models (local or cloud), or try e.g. “open Notes”, “click Save”, “set Email to ada@example.com”, “turn on Dark Mode”, “press command+n”."
    }
}

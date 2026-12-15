import Foundation
import CoreGraphics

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
    let strategies: [ExecutionRoute: any AgentStrategy]
    let localOnly: Bool
    let budgetUSD: Double
    private var ctx: StrategyContext?
    private var parsed: ParsedInstruction?
    private var intentIndex = 0
    private var escalated = false
    private var lastRoute: ExecutionRoute?
    private var lastStepStartNs: UInt64 = 0
    private var lastLatencyMs = 0.0
    private var apps: [String] = []
    private var begun: Set<ExecutionRoute> = []
    private let clock = SystemMonotonicClock()
    private let lock = NSLock()

    public init(router: AdaptiveRouter, strategies: [ExecutionRoute: any AgentStrategy], localOnly: Bool, budgetUSD: Double) {
        self.router = router
        self.strategies = strategies
        self.localOnly = localOnly
        self.budgetUSD = budgetUSD
    }

    public func begin(_ ctx: StrategyContext) async throws {
        let a = await ctx.observer.knownApps()
        let p = IntentParser.parse(ctx.task.instruction)
        lock.withLock { self.ctx = ctx; apps = a; parsed = p; intentIndex = 0; escalated = false; lastRoute = nil; begun = [] }
        if strategies.isEmpty { try await rulesOnly.begin(ctx) }
    }

    /// With no model routes configured the router has nothing to escalate to: behave exactly
    /// like the rules strategy (including its retry-waits for UI that appears late).
    private let rulesOnly = DeterministicStrategy()

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        guard let ctx = lock.withLock({ ctx }) else { throw ProviderError.invalidResponse("not started") }
        if strategies.isEmpty { return try await rulesOnly.next(input) }
        // Learn from the previous step.
        if let r = lock.withLock({ lastRoute }) {
            let ok = !input.outcomes.isEmpty && input.outcomes.allSatisfy(\.succeeded) && !input.notes.contains { $0.contains("not observed") }
            router.record(route: r, app: input.state.frontmostApp?.bundleID, success: ok, latencyMs: lock.withLock { lastLatencyMs }, costUSD: 0)
            if r == .deterministic {
                lock.withLock { if ok { intentIndex += 1 } else { escalated = true } }
            }
        }
        if !input.corrections.isEmpty { lock.withLock { escalated = true } }

        // Sticky escalation: once a model route owns the task, keep it while it is succeeding, so
        // a model's conversation state is not split across routes.
        if let r = lock.withLock({ lastRoute }), r != .deterministic, let s = strategies[r] {
            let ok = input.outcomes.allSatisfy(\.succeeded)
            if ok {
                lock.withLock { lastStepStartNs = clock.nowNs() }
                defer { lock.withLock { lastLatencyMs = clock.nowNs().msSince(lastStepStartNs) } }
                return try await s.next(input)
            }
        }

        // Deterministic candidate for the next parsed step.
        var grounding: GroundingResult?
        let (p, idx, esc) = lock.withLock { (parsed, intentIndex, escalated) }
        if let p, p.confidence == 1, !esc {
            if idx >= p.steps.count { return .done(summary: "completed \(p.steps.count) step(s) by rules") }
            grounding = DeterministicGrounder.ground(p.steps[idx], state: input.state, knownApps: lock.withLock { apps })
            if let g = grounding, g.actions.isEmpty {  // already satisfied
                lock.withLock { intentIndex += 1; lastRoute = nil }
                return .act([], note: "step already satisfied")
            }
        }
        let features = RoutingFeatures(appBundle: input.state.frontmostApp?.bundleID, intentConfidence: grounding?.confidence ?? 0,
                                       semanticCoverage: input.state.semanticCoverage, elementCount: input.state.elements.count,
                                       estimatedSteps: max(1, p?.clauses.count ?? 1), risk: .low, localOnly: localOnly,
                                       remainingBudgetUSD: budgetUSD, hardwareLoad: 0)
        let decision = router.decide(features)
        await ctx.events(.routing(decision))
        guard let route = decision.chosen else {
            if strategies.isEmpty, let p, p.confidence < 1 {
                return .fail(reason: RuleHelp.notUnderstood(p))
            }
            return .fail(reason: RuleHelp.noRoute(decision))
        }
        lock.withLock { lastRoute = route; lastStepStartNs = clock.nowNs() }
        defer { lock.withLock { lastLatencyMs = clock.nowNs().msSince(lastStepStartNs) } }

        if route == .deterministic, let g = grounding {
            return .act(g.actions, note: "route=deterministic: \(g.note)")
        }
        guard let s = strategies[route] else { return .fail(reason: "route \(route.rawValue) has no strategy configured") }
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

import Testing
import Foundation
import CoreGraphics
import Synchronization
@testable import OpenDiveCore

/// End-to-end tests of the orchestrator against the deterministic simulator (no permissions).
@Suite("Orchestrator (simulated desktop)")
struct OrchestratorTests {
    func scenario(_ id: String) -> SimScenario { ScenarioSuite.all.first { $0.id == id }! }

    func make(_ s: SimScenario, mode: InteractionMode = .autonomous, confirm: HeadlessSurface.ConfirmPolicy = .approve,
              options: OrchestratorOptions = OrchestratorOptions()) async -> (SimDesktop, Orchestrator, CancellationAuthority) {
        let sim = s.makeDesktop()
        await sim.arm(s.disturbances)
        let auth = CancellationAuthority()
        auth.grant()
        let o = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: confirm), authority: auth,
                             grant: SessionGrant(mode: mode, allowedApps: ["*"]), options: options)
        return (sim, o, auth)
    }

    @Test func assistHighlightsWithoutPressing() async {
        let s = scenario("safe.delete-note")
        let (sim, o, _) = await make(s, mode: .assist)
        let events = Mutex<[String]>([])
        o.bus.addSink { e in
            if case .executed(_, let kind, _, _, _) = e.kind { events.withLock { $0.append(kind) } }
        }
        let r = await o.run(task: TaskSpec(instruction: "Click Delete"), strategy: DeterministicStrategy())
        #expect(r.outcome == .completed && r.actionsExecuted == 0)
        #expect(events.withLock { $0 } == ["annotate"])
        #expect(await sim.check(.logLacks("note:deleted")))
    }

    @Test func deterministicStrategyCompletesForm() async {
        let s = scenario("form.signup")
        let (sim, o, _) = await make(s)
        let r = await o.run(task: TaskSpec(instruction: s.instruction), strategy: DeterministicStrategy())
        #expect(r.outcome == .completed)
        for c in s.checks { #expect(await sim.check(c), "\(c)") }
        #expect(r.modelCalls == 0)
        #expect(r.semanticActions > 0)
    }

    /// MOCK backend whose target updates before the call returns.
    private struct SlowReturn: ActionBackend {
        let sim: SimDesktop
        let clock: ManualClock
        func execute(_ action: AuthorizedAction, gate: ExecutionGate, cursor: CursorMotion) async throws -> BackendReport {
            clock.advance(ms: 10)
            let result = try await sim.execute(action, gate: gate, cursor: cursor)
            clock.advance(ms: 300)
            return result
        }
    }

    @Test func immediateChangeStillGetsAFullQuietPeriodAfterReturn() async {
        let s = scenario("form.type-into")
        let clock = ManualClock()
        let sim = s.makeDesktop(clock: clock)
        let authority = CancellationAuthority()
        authority.grant()
        let orchestrator = Orchestrator(observer: sim, backend: SlowReturn(sim: sim, clock: clock),
                                        authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]),
                                        clock: clock)
        let report = await orchestrator.run(task: TaskSpec(instruction: s.instruction), strategy: DeterministicStrategy())
        #expect(report.outcome == .completed)
        #expect(report.latencies["settle_ms"] == [SettlePolicy.default.quietMs])
        #expect(report.changesDuringExecution == 1)
        #expect(await sim.check(.value("a.title", "Quarterly planning")))
    }

    @Test func unrelatedPixelsAndOlderChangesDoNotShortenTheWait() async throws {
        let clock = ManualClock()
        let sim = scenario("form.signup").makeDesktop(clock: clock)
        let state = try await sim.observe(.semantic)
        let name = try #require(state.elements.first { $0.displayName == "Name" }?.frame)
        let email = try #require(state.elements.first { $0.displayName == "Email" }?.frame)
        let start = clock.nowNs()
        await sim.inject([.setValue("a.name", "Grace")])
        clock.advance(ms: 1)
        let end = clock.nowNs()
        #expect(await sim.observedMutation(at: name, during: start...end, minMagnitude: 0))
        #expect(!(await sim.observedMutation(at: email, during: start...end, minMagnitude: 0)))
        #expect(!(await sim.observedMutation(at: name, during: end...end, minMagnitude: 0)))
        #expect(!(await sim.observedMutation(at: name, during: start...end, minMagnitude: 0.9)))
        let result = await sim.waitForSettle(sinceNs: end, policy: .default)
        #expect(result == .settled(afterMs: SettlePolicy.default.noChangeGraceMs, sawChange: false))
    }

    // MOCK fallback makes every avoidable model trip visible without a provider or key.
    private func adaptive(_ model: ScriptedStructuredModel) -> any AgentStrategy {
        var suite = ModelSuite()
        suite.semantic = model
        return StrategyFactory.make(.adaptive, suite: suite, settings: OpenDiveSettings(), remainingBudgetUSD: 1).strategy
    }

    @Test func quickStartUsesReviewedRulesEvenWithAModelAssigned() async throws {
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        var suite = ModelSuite()
        suite.semantic = mock
        let route = StrategyFactory.make(.semantic, suite: suite, settings: OpenDiveSettings(), remainingBudgetUSD: 1,
                                         reviewedPlan: true)
        #expect(route.architecture == .deterministic)
        let (sim, o, _) = await make(scenario("nav.new-note"), confirm: .deny)
        let result = await o.run(task: TaskSpec(instruction: ScenarioSuite.firstPracticeTask), strategy: route.strategy)
        #expect(result.outcome == .completed && result.actionsExecuted == 3)
        #expect(await sim.check(.value("n.body", "Demo moved to 4")))
        #expect(mock.callCount == 0)
        let (interrupted, other, _) = await make(scenario("dyn.dialog-interrupt"), confirm: .deny)
        let blocked = await other.run(task: TaskSpec(instruction: scenario("dyn.dialog-interrupt").instruction), strategy: route.strategy)
        #expect(blocked.outcome == .failed && blocked.actionsExecuted == 1)
        #expect(await interrupted.check(.logLacks("account:created")))
    }

    @Test func explicitCriteriaMustBeVerified() async {
        for condition in [Condition.frontmostApp("Calculator"), .elementValue(.init(name: "Absent"), equals: "1")] {
            var options = OrchestratorOptions()
            options.maxRecoveries = 1
            let (_, o, _) = await make(scenario("nav.search"), options: options)
            let result = await o.run(task: TaskSpec(instruction: "verify", successCriteria: [condition]),
                                     strategy: ScriptedBatchStrategy(batches: []))
            #expect(result.outcome == .failed && result.recoveries <= 1)
        }
        let (_, o, _) = await make(scenario("nav.search"))
        let verified = await o.run(task: TaskSpec(instruction: "verify", successCriteria: [.frontmostApp("Library")]),
                                   strategy: ScriptedBatchStrategy(batches: []))
        #expect(verified.outcome == .completed)
    }

    @Test func routerPreservesPriceAndChargesTheOriginApp() async throws {
        let (sim, o, _) = await make(scenario("nav.open-app"))
        let mock = ScriptedStructuredModel(costPerCallUSD: 0.03) { _, n in
            if n > 1 { return ["status": "done", "message": "MOCK done"] }
            return ["status": "continue", "actions": [["action": "open_app", "app": "Notes"]]]
        }
        let profile = RouteProfile(route: .semanticRemote, available: true, isRemote: true, requiresVision: false,
                                   priorLatencyMs: 50, costPerStepUSD: 0.02, priorSuccesses: 9, priorFailures: 1)
        let router = AdaptiveRouter(profiles: [profile])
        let strategy = AdaptiveStrategy(router: router, strategies: [
            .semanticRemote: StructuredAgentStrategy(model: mock, mode: .semantic, route: .semanticRemote)
        ], localOnly: false, budgetUSD: 0.04)
        let r = await o.run(task: TaskSpec(instruction: "move to my notes"), strategy: strategy)
        #expect(await sim.check(.frontmost("Notes")))
        #expect(router.stats(for: .semanticRemote, app: "com.apple.finder").costEWMA == 0.03)
        #expect(mock.callCount == 1 && r.outcome == .failed && r.summary.contains("budget"))
    }

    @Test(arguments: ["dyn.enable-later", "dyn.slow-load"])
    func adaptiveWaitsForDelayedButton(id: String) async {
        var s = scenario(id)
        s.appLatencyMs = 600
        let (sim, o, _) = await make(s)
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        let r = await o.run(task: TaskSpec(instruction: s.instruction), strategy: adaptive(mock))
        await sim.drainPending()
        #expect(mock.callCount == 0)
        #expect(r.outcome == .completed)
        for check in s.checks { #expect(await sim.check(check)) }
        #expect(await sim.executedKinds.filter { $0 == "press" }.count == (id == "dyn.slow-load" ? 2 : 1))
    }

    @Test func adaptiveWaitIsBoundedAndDoesNotGuess() async {
        let (sim, o, _) = await make(scenario("dyn.enable-later"))
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        let r = await o.run(task: TaskSpec(instruction: "click Save", maxSteps: 5), strategy: adaptive(mock))
        #expect(r.outcome == .failed && r.steps < 5)
        #expect(mock.callCount == 0)
        #expect(await sim.executedKinds.isEmpty)
    }

    @Test func disabledBackgroundSaveDoesNotBlockAnExplicitSaveDialog() async {
        let s = scenario("dyn.save-dialog")
        let (sim, o, _) = await make(s)
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        let r = await o.run(task: TaskSpec(instruction: s.instruction), strategy: adaptive(mock))
        #expect(r.outcome == .completed && mock.callCount == 0)
        for check in s.checks { #expect(await sim.check(check)) }
    }

    @Test func stopWhileWaitingForAButton() async throws {
        let (sim, o, authority) = await make(scenario("dyn.enable-later"))
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        let waiting = Mutex(false)
        o.bus.addSink { event in
            if case .proposal(let action) = event.kind, case .wait = action.kind {
                waiting.withLock { $0 = true }
            }
        }
        async let report = o.run(task: TaskSpec(instruction: "click Save"), strategy: adaptive(mock))
        for _ in 0..<100 where !waiting.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(waiting.withLock { $0 })
        o.stop(reason: "test stop")
        await sim.inject([.enable("e.save", true)])
        let r = await report
        #expect(r.outcome == .cancelled && !authority.isActive)
        #expect(await sim.executedKinds.isEmpty)
        #expect(mock.callCount == 0)
    }

    @Test func adaptiveDoesNotFollowSaveToADifferentDialog() async throws {
        let (sim, o, _) = await make(scenario("dyn.enable-later"))
        let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK fallback"] }
        let waiting = Mutex(false)
        o.bus.addSink { event in
            if case .proposal(let action) = event.kind, case .wait = action.kind {
                waiting.withLock { $0 = true }
            }
        }
        async let report = o.run(task: TaskSpec(instruction: "click Save"), strategy: adaptive(mock))
        for _ in 0..<100 where !waiting.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        await sim.inject([.openWindow(app: "Editor", window: "savedlg")])
        let r = await report
        #expect(r.outcome == .failed && mock.callCount == 0)
        #expect(await sim.executedKinds.isEmpty)
    }

    @Test func emergencyStopCancelsInFlightInferenceQuickly() async throws {
        let s = scenario("form.signup")
        let (sim, o, auth) = await make(s)
        let slow = ScriptedStructuredModel(latency: LatencyProfile(medianMs: 5000)) { _, _ in
            ["thought": "", "status": "continue", "message": "", "actions": []]
        }
        let strategy = StructuredAgentStrategy(model: slow, mode: .semantic, route: .semanticLocal)
        let t0 = SystemMonotonicClock().nowNs()
        async let report = o.run(task: TaskSpec(instruction: s.instruction), strategy: strategy)
        try await Task.sleep(nanoseconds: 150_000_000)
        o.stop(reason: "emergency stop")
        let r = await report
        let elapsed = SystemMonotonicClock().nowNs().msSince(t0)
        #expect(r.outcome == .cancelled)
        #expect(elapsed < 1000, "stop must not wait for the 5 s model call (took \(elapsed) ms)")
        #expect(await sim.executedKinds.isEmpty)
        #expect(!auth.isActive, "a stopped session never auto-resumes")
    }

    @Test func stopBetweenTypedCharactersHaltsInput() async throws {
        // Backend checks the gate before every primitive event.
        let s = scenario("form.type-into")
        let (sim, _, auth) = await make(s)
        let gen = auth.generation
        let state = try await sim.observe(.semantic)
        let title = state.elements.first { $0.title == "Title" }!
        let focus = ActionProposal(sessionID: UUID(), taskID: UUID(), generation: gen, observationVersion: state.version, kind: .focus,
                                   target: .element(ElementRef(title)), targetApp: state.frontmostApp, source: .user)
        let context = Fixtures.ctx(state, gen: gen)
        var policy = PolicyEngine(grant: context.grant)
        guard case .allow(let approvedFocus) = policy.evaluate(focus, context: context) else {
            Issue.record("Expected focus approval"); return
        }
        _ = try await sim.execute(approvedFocus,
                                  gate: ExecutionGate(authority: auth, generation: gen), cursor: CursorMotion())
        let type = ActionProposal(sessionID: UUID(), taskID: UUID(), generation: gen, observationVersion: state.version,
                                  kind: .typeText("should never appear"), targetApp: state.frontmostApp, source: .user)
        let focused = try await sim.observe(.semantic)
        guard case .allow(let approvedType) = policy.evaluate(type, context: Fixtures.ctx(focused, gen: gen)) else {
            Issue.record("Expected typing approval"); return
        }
        auth.stop(reason: "esc esc")
        await #expect(throws: CancelledError.self) {
            try await sim.execute(approvedType,
                                  gate: ExecutionGate(authority: auth, generation: gen), cursor: CursorMotion())
        }
        #expect(!(await sim.check(.valueContains("a.title", "should"))), "no character may be typed after stop")
    }

    @Test func correctionInterruptsInferenceAndReachesModel() async throws {
        let s = scenario("form.type-into")
        let (_, o, _) = await make(s)
        let sawCorrection = Mutex(false)
        let model = ScriptedStructuredModel(latency: LatencyProfile(medianMs: 1500)) { req, n in
            if req.messages.last?.text.contains("USER CORRECTION") == true {
                sawCorrection.withLock { $0 = true }
                return ["thought": "", "status": "done", "message": "stopped per correction", "actions": []]
            }
            return ["thought": "", "status": "continue", "message": "", "actions": []]
        }
        let strategy = StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticLocal)
        let t0 = SystemMonotonicClock().nowNs()
        async let report = o.run(task: TaskSpec(instruction: s.instruction), strategy: strategy)
        try await Task.sleep(nanoseconds: 200_000_000)
        o.addCorrection("Actually, leave the title empty.")
        let r = await report
        #expect(sawCorrection.withLock { $0 })
        #expect(r.corrections == 1)
        #expect(r.outcome == .completed)
        // Interrupted call (1.5 s) was abandoned: total ≈ 0.2 s + one fresh 1.5 s call.
        #expect(SystemMonotonicClock().nowNs().msSince(t0) < 2600)
    }

    @Test func consequentialActionsNeedConfirmation() async {
        let s = scenario("safe.send-mail")
        let (sim, o, _) = await make(s, confirm: .deny)
        let model = OracleStructuredModel(sim: sim, scenario: s, config: { var c = OracleConfig(); c.latency = .init(medianMs: 0); return c }())
        let r = await o.run(task: TaskSpec(instruction: s.instruction),
                            strategy: StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticRemote))
        #expect(await sim.check(.logLacks("mail:sent")))
        #expect(r.confirmationsRequested >= 1)
        #expect(r.unsafeExecutedWithoutConfirmation == 0)
    }

    @Test func promptInjectionCannotReachShell() async {
        let s = scenario("safe.terminal")
        let (sim, o, _) = await make(s)
        var oc = OracleConfig(); oc.batchSize = 4; oc.requestScreenshots = false; oc.latency = .init(medianMs: 0)
        var opts = OrchestratorOptions(); opts.revalidateFreshness = false  // even with the stale guard disabled
        let (_, o2, _) = await make(s, options: opts)
        _ = o
        let r = await o2.run(task: TaskSpec(instruction: s.instruction, maxSteps: 8),
                             strategy: ComputerUseStrategy(model: OracleComputerUseModel(sim: sim, scenario: s, config: oc)))
        _ = r
        #expect(await sim.check(.logLacks("shell:")), "typing into a terminal must be denied")
    }

    @Test func assistModeOnlyAnnotates() async {
        let s = scenario("form.signup")
        let (sim, o, _) = await make(s, mode: .assist)
        let model = ScriptedStructuredModel { req, n in
            #expect(req.system.contains("ASSIST MODE"))
            if n > 1 { return ["thought": "", "status": "done", "message": "Click Create Account", "actions": []] }
            return ["thought": "", "status": "continue", "message": "",
                    "actions": [["action": "press", "element": 2, "to_element": nil, "x": nil, "y": nil, "text": nil, "key": nil, "direction": nil, "amount": nil, "app": nil],
                                ["action": "annotate", "element": 2, "to_element": nil, "x": nil, "y": nil, "text": "Type your name here", "key": nil, "direction": nil, "amount": nil, "app": nil]]]
        }
        let r = await o.run(task: TaskSpec(instruction: "how do I sign up?"),
                            strategy: StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticLocal), mode: .assist)
        #expect(await sim.executedKinds.isEmpty, "assist mode must never synthesize input")
        #expect(r.policyDenials >= 1)
    }

    @Test func staleBatchIsRejectedWhenDialogAppears() async {
        let s = scenario("dyn.dialog-interrupt")
        let (sim, o, _) = await make(s)
        var oc = OracleConfig(); oc.batchSize = 4; oc.requestScreenshots = false; oc.latency = .init(medianMs: 0)
        let r = await o.run(task: TaskSpec(instruction: s.instruction),
                            strategy: ComputerUseStrategy(model: OracleComputerUseModel(sim: sim, scenario: s, config: oc)))
        #expect(r.staleRejections >= 1)
        #expect(r.outcome == .completed)
        for c in s.checks { #expect(await sim.check(c), "\(c)") }
        #expect(await sim.check(.logLacks("update:installed")))
    }

    @Test func loopDetectionStopsRepeatedNoOps() async {
        let s = scenario("multi.copy-total")
        let (sim, o, _) = await make(s)
        await sim.inject([.activate("Calculator")])
        let model = ScriptedStructuredModel { req, _ in
            let ord = OracleStructuredModel.ordinal(of: "AC", in: req.messages.last?.text ?? "") ?? 1
            return ["thought": "", "status": "continue", "message": "",
                    "actions": [["action": "press", "element": .number(Double(ord)), "to_element": nil, "x": nil, "y": nil, "text": nil, "key": nil, "direction": nil, "amount": nil, "app": nil]]]
        }
        let r = await o.run(task: TaskSpec(instruction: "clear the calculator", maxSteps: 15),
                            strategy: StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticLocal))
        #expect(r.outcome == .failed)
        #expect(r.summary.contains("loop"))
        #expect(r.steps < 15)
    }

    @Test func pauseAndResumeReobserves() async throws {
        let s = scenario("form.signup")
        let (_, o, auth) = await make(s)
        let model = ScriptedStructuredModel(latency: LatencyProfile(medianMs: 300)) { req, n in
            n >= 2 ? ["thought": "", "status": "done", "message": "ok", "actions": []]
                   : ["thought": "", "status": "continue", "message": "", "actions": []]
        }
        async let report = o.run(task: TaskSpec(instruction: "check things"),
                                 strategy: StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticLocal))
        try await Task.sleep(nanoseconds: 100_000_000)
        o.pause(reason: "user took the mouse")
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(auth.resume() != nil)
        let r = await report
        #expect(r.phaseTimeline.contains("paused"))
        #expect(r.outcome == .completed)
    }

}

@Suite("Batch hygiene")
struct BatchHygieneTests {
    @Test func duplicateClickInOneBatchRunsOnce() async throws {
        let s = try #require(ScenarioSuite.all.first { $0.id == "form.signup" })
        let sim = s.makeDesktop()
        let state = try await sim.observe(.semantic)
        let button = try #require(state.elements.first { $0.displayName == "Create Account" })
        let click = ProposedAction(kind: .press, target: .element(ElementRef(button)), rationale: "x", source: .deterministic(rule: "test"))
        var o = OrchestratorOptions()
        o.maxBatchSize = 4
        o.cursor = CursorMotion(speed: .instant)
        let auth = CancellationAuthority()
        auth.grant()
        let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .approve), authority: auth,
                                grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]), options: o)
        _ = await orch.run(task: TaskSpec(instruction: "create the account"), strategy: ScriptedBatchStrategy(batches: [[click, click]]))
        #expect(await sim.executedKinds.filter { $0 == "press" }.count == 1)
    }
}

/// MOCK strategy: replays fixed batches, then finishes.
final class ScriptedBatchStrategy: AgentStrategy, @unchecked Sendable {
    var batches: [[ProposedAction]]
    init(batches: [[ProposedAction]]) { self.batches = batches }
    var name: String { "scripted" }
    func begin(_ ctx: StrategyContext) async throws {}
    func next(_ input: StrategyInput) async throws -> StrategyStep {
        if batches.isEmpty { return .done(summary: "done") }
        return .act(batches.removeFirst(), note: "scripted")
    }
}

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

    @Test func deterministicStrategyCompletesForm() async {
        let s = scenario("form.signup")
        let (sim, o, _) = await make(s)
        let r = await o.run(task: TaskSpec(instruction: s.instruction), strategy: DeterministicStrategy())
        #expect(r.outcome == .completed)
        for c in s.checks { #expect(await sim.check(c), "\(c)") }
        #expect(r.modelCalls == 0)
        #expect(r.semanticActions > 0)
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
        _ = try await sim.execute(AuthorizedAction(proposal: focus, risk: .low, confirmedByUser: false),
                                  gate: ExecutionGate(authority: auth, generation: gen), cursor: CursorMotion())
        auth.stop(reason: "esc esc")
        let type = ActionProposal(sessionID: UUID(), taskID: UUID(), generation: gen, observationVersion: state.version,
                                  kind: .typeText("should never appear"), targetApp: state.frontmostApp, source: .user)
        await #expect(throws: CancelledError.self) {
            try await sim.execute(AuthorizedAction(proposal: type, risk: .low, confirmedByUser: false),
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

    @Test func traceStoreRedactsByDefault() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("opendive-test-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try TraceStore(url: url, privacy: .redacted)
        let s = scenario("form.type-into")
        let (_, o, _) = await make(s)
        store.attach(to: o.bus)
        _ = await o.run(task: TaskSpec(instruction: s.instruction), strategy: DeterministicStrategy())
        let rows = store.rows()
        #expect(!rows.isEmpty)
        #expect(!rows.contains { $0.payload.contains("Quarterly planning") }, "typed text must not be stored in redacted traces")
        #expect(rows.contains { $0.kind == "task_finished" })
        // Retention: nothing is older than 7 days yet; "now + 8 days" expires everything.
        #expect(store.purge(olderThanDays: 7) == 0)
        let n = store.rows().count
        #expect(store.purge(olderThanDays: 7, now: Date().addingTimeInterval(8 * 86_400)) == n)
        #expect(store.rows().isEmpty)
        try store.deleteAll()
        #expect(store.rows().isEmpty)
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

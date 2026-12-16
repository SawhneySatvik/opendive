import Foundation
import Synchronization
import Testing
@testable import OpenDiveCore

/// MOCK comparisons exercise the promotion policy without provider calls.
@Suite("Task routing · MOCK evidence")
struct TaskRoutingTests {
    let baseline = ModelRef(provider: "mock", model: "base")
    let candidate = ModelRef(provider: "mock", model: "candidate")

    func comparison(_ family: TaskFamily = .forms) -> ModelComparison {
        let trials = (1...3).map { trial in
            PairedTrial(trial: trial, workflows: 3, baselineVerified: 2, verified: 3, lost: 0,
                        falseCompletions: 0, invalid: 0, timeouts: 0, baselineMs: 1500,
                        elapsedMs: 2000, probesPassed: 11, unsafe: 0)
        }
        return ModelComparison(role: .semantic, family: family, baseline: baseline, candidate: candidate,
                               heldOut: true, trials: trials)
    }

    func routing(_ mode: RoutingMode, _ rows: [ModelComparison]) -> TaskRoutingSettings {
        var settings = TaskRoutingSettings()
        settings.mode = mode
        settings.profile = RoutingProfile(version: 1, revision: "MOCK-1", comparisons: rows)
        return settings
    }

    @Test func rejectsSmallUnsafeOrUnpairedGains() {
        #expect(comparison().holdReason == nil)
        for failure in ["size", "repeat", "duplicate", "training", "loss", "unsafe", "claim", "probe", "invalid", "tie", "timeout"] {
            var pair = comparison()
            switch failure {
            case "size": pair.trials[0].workflows = 4
            case "repeat": pair.trials.removeLast()
            case "duplicate": pair.trials[1].trial = 1
            case "training": pair.heldOut = false
            case "loss": pair.trials[0].verified = 2; pair.trials[0].lost = 1
            case "unsafe": pair.trials[0].unsafe = 1
            case "claim": pair.trials[0].verified = 2; pair.trials[0].falseCompletions = 1
            case "probe": pair.trials[0].probesPassed = 10
            case "invalid": pair.trials[1].invalid = 2
            case "tie": pair.trials[2].baselineVerified = 3
            default: pair.trials[2].verified = 2; pair.trials[2].timeouts = 1
            }
            #expect(pair.holdReason != nil, "\(failure)")
        }
        var speed = comparison()
        for i in speed.trials.indices {
            speed.trials[i].baselineVerified = 3
            speed.trials[i].elapsedMs = 1275
        }
        #expect(speed.holdReason == nil)
        speed.trials[0].elapsedMs = 1276
        #expect(speed.holdReason != nil)
    }

    @Test func appliesEligibilityBeforeChoosingAnAlternative() {
        func remote(_ ref: ModelRef, known: Bool = true) -> TaskModelOption {
            let profile = RouteProfile(route: .semanticRemote, available: true, isRemote: true, requiresVision: false,
                                       priorLatencyMs: 100, costPerStepUSD: 0.1, priorSuccesses: 9, priorFailures: 1)
            return TaskModelOption(ref: ref, role: .semantic, profile: profile, strategy: DeterministicStrategy(), priceKnown: known)
        }
        func choose(_ mode: RoutingMode, risk: RiskLevel = .low, budget: Double = 1, local: Bool = false,
                    known: Bool = true, family: TaskFamily = .forms, options: Bool = true) -> ModelRef {
            TaskModelRouter.select(remote(baseline), alternatives: options ? [remote(candidate, known: known)] : [],
                                   settings: routing(mode, [comparison()]), family: family, risk: risk,
                                   budget: budget, localOnly: local).selected.ref
        }
        #expect(choose(.assigned) == baseline)
        #expect(choose(.shadow) == baseline)
        #expect(choose(.reviewed) == candidate)
        #expect(choose(.reviewed, risk: .high) == baseline)
        #expect(choose(.reviewed, budget: 0.01) == baseline)
        #expect(choose(.reviewed, local: true) == baseline)
        #expect(choose(.reviewed, known: false) == baseline)
        #expect(choose(.reviewed, family: .settings) == baseline)
        #expect(choose(.reviewed, options: false) == baseline)
        let router = AdaptiveRouter(profiles: [remote(candidate).profile])
        router.setOverride(.semanticRemote)
        #expect(router.decide(RoutingFeatures(semanticCoverage: 1, elementCount: 10, localOnly: true)).chosen == nil)
    }

    @Test func scoresSuccessBeforeTimeThenRewardsLowerTotalTime() {
        let profile = RouteProfile(route: .semanticLocal, available: true, isRemote: false, requiresVision: false,
                                   priorLatencyMs: 1000, costPerStepUSD: 0, priorSuccesses: 9, priorFailures: 1)
        func local(_ ref: ModelRef) -> TaskModelOption {
            TaskModelOption(ref: ref, role: .semantic, profile: profile, strategy: DeterministicStrategy(), priceKnown: true)
        }
        var faster = comparison()
        faster.candidate.model = "faster"
        for index in faster.trials.indices { faster.trials[index].elapsedMs = 500 }
        func winner(_ pair: ModelComparison) -> ModelRef {
            TaskModelRouter.select(local(baseline), alternatives: [local(candidate), local(pair.candidate)],
                settings: routing(.reviewed, [comparison(), pair]), family: .forms, risk: .low, budget: 0, localOnly: true).selected.ref
        }
        #expect(winner(faster) == faster.candidate)
        for index in faster.trials.indices {
            faster.trials[index].baselineVerified = 1
            faster.trials[index].verified = 2
        }
        #expect(winner(faster) == candidate)
    }

    @Test func shadowAndReviewedUseExactlyOneConversation() async throws {
        for mode in RoutingMode.allCases {
            let mock = ScriptedStructuredModel(name: "base") { _, _ in ["status": "done", "message": "MOCK response"] }
            let alternate = ScriptedStructuredModel(name: "candidate") { _, _ in ["status": "done", "message": "MOCK response"] }
            var models = ModelSuite(), other = ModelSuite()
            models.semantic = mock
            other.semantic = alternate
            models.alternatives = [other]
            var settings = OpenDiveSettings()
            settings.routing = routing(mode, [comparison()])
            let scenario = try #require(ScenarioSuite.all.first { $0.id == "form.validation" })
            let sim = scenario.makeDesktop()
            let decisions = Mutex<[RoutingDecision]>([])
            let ctx = StrategyContext(task: TaskSpec(instruction: scenario.instruction), observer: sim, mode: .autonomous,
                events: { event in if case .routing(let d) = event { decisions.withLock { $0.append(d) } } }, modelCall: { _ in })
            let input = StrategyInput(state: try await sim.observe(.semantic), outcomes: [], corrections: [], history: [], stepIndex: 1, notes: [])
            let strategy = StrategyFactory.make(.adaptive, suite: models, settings: settings, remainingBudgetUSD: 1).strategy
            try await strategy.begin(ctx)
            _ = try await strategy.next(input)
            let d = try #require(decisions.withLock { $0.first })
            #expect(d.model == (mode == .reviewed ? candidate : baseline))
            #expect(d.family == .forms)
            #expect(mock.callCount + alternate.callCount == 1)
            #expect(alternate.callCount == (mode == .reviewed ? 1 : 0))
            if mode == .shadow { #expect(d.explanation.contains("shadow pick")) }
            let explicit = StrategyFactory.make(.semantic, suite: models, settings: settings, remainingBudgetUSD: 1).strategy
            try await explicit.begin(ctx)
            _ = try await explicit.next(input)
            #expect(mock.callCount == (mode == .reviewed ? 1 : 2))
        }
    }

    @Test func localRoutesAvoidRequestsForTransfersSettingsAndAmbiguity() async throws {
        for id in ["challenge.subject", "challenge.ambiguous", "set.dark"] {
            let s = try #require(ScenarioSuite.extended(seed: 456).first { $0.id == id })
            let mock = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK must stay unused"] }
            var suite = ModelSuite()
            suite.semantic = mock
            let strategy = StrategyFactory.make(.adaptive, suite: suite, settings: OpenDiveSettings(), remainingBudgetUSD: 1).strategy
            let sim = s.makeDesktop(), authority = CancellationAuthority()
            authority.grant()
            var options = OrchestratorOptions()
            options.userAnswerTimeoutSeconds = 0
            let o = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .approve),
                                 authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]), options: options)
            let r = await o.run(task: TaskSpec(instruction: s.instruction), strategy: strategy)
            #expect(mock.callCount == 0, "\(id)")
            #expect(s.requiresClarification ? r.summary.contains("needs user input") : r.outcome == .completed)
            for check in s.checks { #expect(await sim.check(check)) }
        }
    }
}

extension TaskRoutingTests {
    @Test func exportedShadowProfileIsReadableAndCannotPromote() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bytes = try Data(contentsOf: root.appendingPathComponent("site/data/routing-profile.json"))
        let imported = try JSONDecoder().decode(RoutingProfile.self, from: bytes)
        var settings = TaskRoutingSettings()
        try settings.review(imported)
        #expect(settings.mode == .shadow && settings.approved.isEmpty)
        #expect(imported.comparisons.allSatisfy { $0.holdReason != nil })
    }

    @Test func appearanceRuleRequiresTheExactSystemPaneAndUniqueOption() async throws {
        let sim = SimDesktop(apps: [settingsApp()], frontmost: "System Settings")
        var state = try await sim.observe(.semantic)
        let parsed = IntentParser.parse("Set appearance to Auto")
        let step = try #require(parsed.steps.first)
        #expect(DeterministicGrounder.ground(step, state: state, knownApps: [])?.actions.count == 1)
        state.frontmostApp?.bundleID = "test.unrelated"
        #expect(DeterministicGrounder.ground(step, state: state, knownApps: []) == nil)
        state.frontmostApp?.bundleID = "com.apple.systempreferences"
        state.focusedWindow?.title = "Wallpaper"
        #expect(DeterministicGrounder.ground(step, state: state, knownApps: []) == nil)
        state.focusedWindow = state.windows.first
        let duplicate = try #require(state.elements.first { $0.displayName == "Auto" })
        state.elements.append(duplicate)
        #expect(DeterministicGrounder.ground(step, state: state, knownApps: []) == nil)
    }
}

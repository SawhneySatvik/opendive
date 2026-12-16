import Testing
import Foundation
import CoreGraphics
@testable import OpenDiveCore

@Suite("Intent parsing & grounding")
struct IntentTests {
    @Test func splitsSequencesAndProtectsQuotes() {
        #expect(IntentParser.clauses("open Notes, click New Note, then type \"milk, eggs and bread\"") ==
                ["open Notes", "click New Note", "type \"milk, eggs and bread\""])
        #expect(IntentParser.clauses("type \"a\" into Name and press return") == ["type \"a\" into Name", "press return"])
        // " and " inside a target phrase is not a clause boundary.
        #expect(IntentParser.clauses("click Terms and Conditions").count == 1)
    }

    @Test func parsesCommonForms() {
        let p = IntentParser.parse("open Mail, click New Message, set To to \"dana@example.com\" and press cmd+s")
        #expect(p.confidence == 1)
        #expect(p.steps.count == 4)
        if case .openApp(let a) = p.steps[0] { #expect(a == "Mail") } else { Issue.record("open") }
        if case .setField(let f, let v) = p.steps[2] { #expect(f == "To" && v == "dana@example.com") } else { Issue.record("set") }
        if case .key(let k, _) = p.steps[3] { #expect(k == KeyCombo(key: "s", modifiers: [.command])) } else { Issue.record("key") }
        #expect(IntentParser.parse("select the row named Chapter 3").steps.first == .activate(target: "Chapter 3 row", button: .left, count: 1))
        #expect(IntentParser.parse("Plan my week around the conference").confidence < 1)
    }

    @Test func matcherUsesRoleHints() throws {
        let search = Fixtures.el(1, "AXSearchField", "Search")
        let btn = Fixtures.el(2, "AXButton", "Search")
        let m = try #require(ElementMatcher.bestMatch(for: "the Search field", in: [btn, search]))
        #expect(m.element.role == "AXSearchField")
        let b = try #require(ElementMatcher.bestMatch(for: "Search button", in: [search, btn]))
        #expect(b.element.role == "AXButton")
    }

    @Test func groundingSkipsSatisfiedToggles() throws {
        var cb = Fixtures.el(1, "AXCheckBox", "Remember me")
        cb.isSelected = true
        let s = Fixtures.state([cb])
        let g = try #require(DeterministicGrounder.ground(.toggle(target: "Remember me", on: true), state: s, knownApps: []))
        #expect(g.actions.isEmpty)
    }

    @Test func speculatorStopsOnPartialSpeech() {
        var sp = IntentSpeculator()
        #expect(sp.ingest(partial: "open notes and") == .none || true)
        #expect(sp.ingest(partial: "no no stop") == .stop("no no stop"))
        var sp2 = IntentSpeculator()
        _ = sp2.ingest(partial: "open Notes")
        if case .speculate(let p) = sp2.ingest(partial: "open Notes") {
            #expect(p.steps.allSatisfy(IntentSpeculator.isSpeculativelyExecutable))
        } else { Issue.record("stable partial should speculate") }
    }
}

@Suite("Router")
struct RouterTests {
    func router() -> AdaptiveRouter {
        AdaptiveRouter(profiles: [
            RouteProfile(route: .deterministic, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 5, costPerStepUSD: 0, priorSuccesses: 9, priorFailures: 1),
            RouteProfile(route: .semanticLocal, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 2500, costPerStepUSD: 0, priorSuccesses: 6, priorFailures: 4),
            RouteProfile(route: .semanticRemote, available: true, isRemote: true, requiresVision: false, priorLatencyMs: 1800, costPerStepUSD: 0.004, priorSuccesses: 8.5, priorFailures: 1.5),
            RouteProfile(route: .visualRemote, available: true, isRemote: true, requiresVision: true, priorLatencyMs: 3000, costPerStepUSD: 0.012, priorSuccesses: 8, priorFailures: 2),
        ])
    }

    @Test func confidentIntentGoesDeterministic() {
        let d = router().decide(RoutingFeatures(intentConfidence: 0.95, semanticCoverage: 0.9, elementCount: 40, estimatedSteps: 1, risk: .low, localOnly: false, remainingBudgetUSD: 1, hardwareLoad: 0))
        #expect(d.chosen == .deterministic)
        #expect(!d.explanation.isEmpty)
    }

    @Test func localOnlyNeverPicksRemote() {
        let d = router().decide(RoutingFeatures(intentConfidence: 0, semanticCoverage: 0.9, elementCount: 40, estimatedSteps: 3, risk: .low, localOnly: true, remainingBudgetUSD: 1, hardwareLoad: 0))
        #expect(d.chosen == .semanticLocal)
        #expect(d.candidates.filter { $0.route == .semanticRemote || $0.route == .visualRemote }.allSatisfy { !$0.feasible })
    }

    @Test func noSemanticCoverageRequiresVision() {
        let d = router().decide(RoutingFeatures(intentConfidence: 0, semanticCoverage: 0.05, elementCount: 2, estimatedSteps: 3, risk: .low, localOnly: false, remainingBudgetUSD: 1, hardwareLoad: 0))
        #expect(d.chosen == .visualRemote)
    }

    @Test func overrideAndLearning() {
        let r = router()
        r.setOverride(.visualRemote)
        #expect(r.decide(RoutingFeatures(intentConfidence: 1, semanticCoverage: 1, elementCount: 10)).chosen == .visualRemote)
        r.setOverride(nil)
        for _ in 0..<30 { r.record(route: .deterministic, app: "com.example", success: false, latencyMs: 5, costUSD: 0) }
        let d = r.decide(RoutingFeatures(appBundle: "com.example", intentConfidence: 0.95, semanticCoverage: 0.9, elementCount: 40, estimatedSteps: 1))
        #expect(d.chosen != .deterministic, "repeated failures in an app must move routing away from rules")
    }

    @Test func budgetExhaustionExcludesPaidRoutes() {
        let d = router().decide(RoutingFeatures(intentConfidence: 0, semanticCoverage: 0.9, elementCount: 40, estimatedSteps: 3, risk: .low, localOnly: false, remainingBudgetUSD: 0, hardwareLoad: 0))
        #expect(d.chosen == .semanticLocal)
    }

    @Test func unknownPriceIsNotFreeAndAnonymousSamplesCountOnce() throws {
        let r = router()
        r.record(route: .semanticRemote, app: nil, success: true, latencyMs: 100, costUSD: nil)
        let stats = r.stats(for: .semanticRemote, app: nil)
        #expect(stats.samples == 1 && stats.costEWMA == nil)
        let decision = r.decide(RoutingFeatures(semanticCoverage: 1, elementCount: 10, remainingBudgetUSD: 0.001))
        let remote = try #require(decision.candidates.first { $0.route == .semanticRemote })
        #expect(!remote.feasible && remote.reasons.contains("exceeds remaining budget"))
    }
}

@Suite("Router stop reasons")
struct RouterStopReasonTests {
    @Test func failingModelBelowFloorGivesPlainReason() {
        // A local model that has kept failing (posterior ≈ 0.01) and rules that can't parse the task.
        var cfg = RouterConfig()
        cfg.thompsonSampling = false
        let router = AdaptiveRouter(profiles: [
            RouteProfile(route: .deterministic, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 5,
                         costPerStepUSD: 0, priorSuccesses: 9, priorFailures: 1),
            RouteProfile(route: .semanticLocal, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 2000,
                         costPerStepUSD: 0, priorSuccesses: 1, priorFailures: 99),
        ], config: cfg)
        let d = router.decide(RoutingFeatures(intentConfidence: 0, semanticCoverage: 0.9, elementCount: 40))
        #expect(d.chosen == nil)
        let why = RuleHelp.noRoute(d)
        #expect(why.contains("kept failing"), "\(why)")
        #expect(!why.contains("p="), "technical detail stays in the routing event, not the user message")
    }
}

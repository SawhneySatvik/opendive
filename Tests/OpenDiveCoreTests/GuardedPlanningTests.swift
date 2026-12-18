import Foundation
import Testing
@testable import OpenDiveCore

@Suite("Control binding, units and guarded planning")
struct GuardedPlanningTests {
    // MOCK text-only local model. Never counted as MLX benchmark evidence.
    private struct MockLocal: LocalPlanProvider {
        let response: JSONValue
        var before: @Sendable () async throws -> Void = {}
        func propose(_ instruction: String) async throws -> JSONValue {
            try await before()
            return response
        }
    }
    private func desktop(_ nodes: [SimNode], name: String = "Studio", title: String = "Edit") -> SimDesktop {
        let app = SimApp(name, bundleID: "test.opendive." + name.lowercased(), pid: 700,
                         windows: [SimWindow("panel", title: title, nodes: nodes)])
        return SimDesktop(apps: [app], frontmost: app.name)
    }

    private func run(_ sim: SimDesktop, _ request: String, local: MockLocal? = nil,
                     answer: String? = nil, authority: CancellationAuthority = CancellationAuthority()) async -> TaskReport {
        authority.grant()
        var options = OrchestratorOptions()
        if answer != nil { options.userAnswerTimeoutSeconds = 2 }
        let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                                authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]),
                                options: options, localPlan: local)
        if let answer {
            orch.bus.addSink { [weak orch] event in
                if case .message(let text) = event.kind, text.hasPrefix("Agent asks:") { orch?.addCorrection(answer) }
            }
        }
        let strategy = AdaptiveStrategy(router: AdaptiveRouter(profiles: []), strategies: [:], localOnly: true, budgetUSD: 0)
        return await orch.run(task: TaskSpec(instruction: request, maxSteps: 10), strategy: strategy)
    }

    @Test func displayUnitConversionsRequireExactDecimalRoundTrips() async {
        for (request, label, prior, expected) in [
            ("1.25 seconds", "Delay (ms)", "0", "1250"),
            ("30 min", "Delay", "4 hours", "0.5 hours"),
            ("1500 milliliters", "Delay [L]", "1", "1.5"),
            ("75%", "Delay (%)", "0", "75"),
            ("2 cm", "Delay (mm)", "3", "20")
        ] {
            let sim = desktop([field("n", label, prior), button("p", "Apply", [.logValue("at:", "n")])])
            let r = await run(sim, "Set Delay to \(request), then press Apply.")
            #expect(r.outcome == .completed && r.actionsExecuted == 2, "\(request) \(r.summary)")
            #expect(await sim.check(.loggedOnce("at:" + expected)))
        }
    }

    @Test func unknownAmbiguousOrIncompatibleUnitsBlockAllActions() async {
        for (quantity, label, prior) in [
            ("5 minutes", "Delay", "5"), ("2 cm", "Delay (s)", "1"), ("3 min", "Delay (s)", "1 ms"),
            ("3 cubits", "Delay (cm)", "0"), ("1 second", "Delay (min)", "0"), ("2 s", "Delay (h)", "0")
        ] {
            let sim = desktop([check("switch", "Quiet"), field("n", label, prior), button("p", "Apply")])
            let r = await run(sim, "Enable Quiet, set Delay to \(quantity), then press Apply.")
            #expect(r.outcome == .failed && r.actionsExecuted == 0, "\(quantity) \(label) \(r.summary)")
        }
    }

    @Test func formattedValuesAreVerifiedBeforeTheNextPress() async {
        for formatted in ["2.00 s", "2 ms", "2.01 s", "2"] {
            let n = field("n", "Delay", "0 s").with { $0.onChange = [.setValue("n", formatted)] }
            let sim = desktop([n, button("p", "Apply", [.log("pressed")])])
            let r = await run(sim, "Adjust Delay to 2000 ms and press Apply.")
            let valid = formatted == "2.00 s"
            #expect((r.outcome == .completed) == valid, "\(formatted) \(r.summary)")
            #expect(await sim.check(.loggedOnce("pressed")) == valid)
        }
    }

    @Test func aliasesStayUniqueAndBoundToTheSameControl() async {
        for duplicate in [false, true] {
            var nodes = [field("a", "FadeSpeed", "0"), check("b", "ShowGrid"), field("c", "line_height", "12")]
            if duplicate { nodes.append(check("x", "show-grid").with { $0.enabled = false }) }
            let sim = desktop(nodes)
            let r = await run(sim, "Adjust fade speed to 8, enable display grid, leave line height unchanged.")
            #expect(r.actionsExecuted == (duplicate ? 0 : 2), "\(r.summary)")
            #expect(await sim.check(.selected("b", !duplicate)))
        }
        let sim = desktop([field("a", "Density", "0"), check("b", "ShowGrid")])
        let r = await run(sim, "Adjust contour density to 8 and enable show grid.")
        #expect(r.outcome == .failed && r.actionsExecuted == 0)
    }

    @Test func newAliasAppearingDuringAWritePreventsTheNextAction() async {
        let sim = desktop([field("a", "Speed", "0").with { $0.onChange = [.show("dup")] },
                           check("b", "ShowGrid"), check("dup", "Show-Grid").with { $0.visible = false }])
        let r = await run(sim, "Adjust Speed to 8, then enable Display Grid.")
        #expect(r.outcome == .failed && r.actionsExecuted == 1)
        #expect(await sim.check(.selected("b", false)))
    }

    @Test func scopeIsRequiredForAnAppPreference() async {
        for app in ["Studio", "Other"] {
            let sim = desktop([popup("theme", "Colour Theme", "Dark", ["Dark", "Light"])], name: app)
            let report = await run(sim, "Please help me change the color theme of Studio to Light.")
            #expect(report.actionsExecuted == (app == "Studio" ? 1 : 0))
        }
    }

    private let request = "Triple Width and double Height."
    private let good: JSONValue = [["scale", "Width", 3], ["scale", "Height", 2]]

    @Test func localPlansAreCheckedBeforeEitherWrite() async throws {
        let plans: [JSONValue] = [
            [], [["scale", "Width", 3]], [["scale", "Height", 2], ["scale", "Width", 3]],
            [["scale", "Width", 3], ["scale", "Height", 3]],
            [["scale", "Width", 3], ["scale", "Height", "2"]],
            [["scale", "Width", 3], ["press", "Apply", true]],
            [["scale", "Width", 3], ["scale", "Width", 2]], good
        ]
        for plan in plans {
            let sim = try #require(ScenarioSuite.practiceForm("studio"))
            let r = await run(sim, request, local: MockLocal(response: plan))
            #expect(r.actionsExecuted == (plan == good ? 2 : 0))
            #expect((r.outcome == .completed) == (plan == good))
            #expect(r.modelCalls == 1 && r.costUSD == 0)
            #expect(await sim.check(.value("width", plan == good ? "60" : "20")))
            #expect(await sim.check(.value("height", plan == good ? "80" : "40")))
        }
    }

    @Test func togglePolarityRulesPriorityAndStop() async throws {
        let sim = try #require(ScenarioSuite.practiceForm("studio"))
        let mock = MockLocal(response: [["toggle", "ShowGrid", false], ["scale", "Width", 2]])
        let wrong = await run(sim, "Enable ShowGrid and double Width.", local: mock)
        #expect(wrong.outcome == .failed && wrong.modelCalls == 1 && wrong.actionsExecuted == 0)
        let fast = await run(sim, "Set Delay to 3 seconds.", local: mock)
        #expect(fast.outcome == .completed && fast.modelCalls == 0)
        let auth = CancellationAuthority()
        let stop = MockLocal(response: good, before: { auth.stop(reason: "MOCK stop") })
        let stopped = await run(sim, request, local: stop, authority: auth)
        #expect(stopped.outcome == .cancelled && stopped.actionsExecuted == 0)
    }

    @Test func changedValuesDuringInferenceInvalidateTheWholePlan() async throws {
        let sim = try #require(ScenarioSuite.practiceForm("studio"))
        let model = MockLocal(response: good, before: { await sim.inject([.setValue("height", "12")]) })
        let r = await run(sim, request, local: model)
        #expect(r.outcome == .failed && r.actionsExecuted == 0)
        #expect(await sim.check(.value("width", "20")))
    }

    private let compound = "I want you to set a reminder around ten am to review the practice outline and also set an alarm at 6pm to take a practice break"

    @Test func pairedScheduleRequiresClarificationAndKeepsBothLabels() async throws {
        let sim = try #require(ScenarioSuite.practiceForm("planner"))
        let parsed = try #require(SchedulePair(compound))
        #expect(parsed.needsTiming && parsed.entries.map(\.time) == ["10:00", "18:00"])
        let unanswered = await run(sim, compound)
        #expect(unanswered.summary.hasPrefix("needs user input") && unanswered.actionsExecuted == 0)
        let changed = await run(sim, compound, answer: "tomorrow at 10am and tomorrow at 7pm")
        #expect(changed.outcome == .failed && changed.actionsExecuted == 0)
        let scheduled = await run(sim, compound, answer: "tomorrow at 10:05am and tomorrow at 6pm")
        #expect(scheduled.outcome == .completed && scheduled.actionsExecuted == 6, "\(scheduled.summary)")
        #expect(await sim.check(.loggedOnce("reminder.saved tomorrow 10:05 · review the practice outline")))
        #expect(await sim.check(.loggedOnce("alarm.saved tomorrow 18:00 · take a practice break")))
        let duplicate = await run(sim, compound, answer: "tomorrow at 10am and tomorrow at 6pm")
        #expect(duplicate.actionsExecuted == 0 && duplicate.outcome == .failed)
    }

    @Test func pairedScheduleRequiresBothFreshReceipts() async throws {
        let task = "Set an alarm tomorrow at 12am to get up and set a reminder tomorrow at 12pm to call Jo."
        let pair = try #require(SchedulePair(task))
        #expect(pair.entries.map(\.time) == ["00:00", "12:00"])
        for failAt in ["alarm", "reminder"] {
            let sim = try #require(ScenarioSuite.practiceForm("planner"))
            let target = try #require(await sim.node(failAt + ".save"))
            target.onPress = [.setValue(failAt + ".saved", "incorrect")]
            let result = await run(sim, task)
            #expect(result.outcome == .failed && result.actionsExecuted == (failAt == "alarm" ? 3 : 6))
        }
        #expect(SchedulePair(task + " and delete everything") == nil)
        #expect(SchedulePair(task.replacingOccurrences(of: "12am", with: "13am")) == nil)
    }
}

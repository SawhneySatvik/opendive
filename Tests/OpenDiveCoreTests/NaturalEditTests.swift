import Foundation
import Synchronization
import Testing
@testable import OpenDiveCore

@Suite("Natural language edits")
struct NaturalEditTests {
    private func desktop(_ nodes: [SimNode]) -> SimDesktop {
        let window = SimWindow("test", title: "Project", nodes: nodes)
        let app = SimApp("Lab", bundleID: "example.lab", pid: 700, windows: [window])
        return SimDesktop(apps: [app], frontmost: app.name)
    }

    private func run(_ sim: SimDesktop, _ instruction: String, model: ScriptedStructuredModel? = nil,
                     events: (@Sendable (AgentEvent) -> Void)? = nil) async -> TaskReport {
        let auth = CancellationAuthority()
        auth.grant()
        let orchestrator = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                                       authority: auth, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]))
        if let events { orchestrator.bus.addSink(events) }
        var suite = ModelSuite()
        suite.semantic = model
        let strategy = StrategyFactory.make(model == nil ? .deterministic : .adaptive, suite: suite,
                                             settings: OpenDiveSettings(), remainingBudgetUSD: 1).strategy
        return await orchestrator.run(task: TaskSpec(instruction: instruction, maxSteps: 6), strategy: strategy)
    }

    @Test func speechAndLiteralPunctuation() {
        #expect(IntentParser.parse("Could you please switch the Blue light off?").steps == [.toggle(target: "Blue light", on: false)])
        #expect(IntentParser.clauses("type 'one, then two and click Save' into Title AND press return") ==
                ["type 'one, then two and click Save' into Title", "press return"])
        #expect(IntentParser.parse("Turn Alerts on").needsAppNames == false)
        #expect(IntentParser.parse("Open Clock").needsAppNames)
        #expect(!IntentParser.parse("Open Clock then do something else").needsAppNames)
        #expect(NaturalEditPlan("Mute Choir and unmute Harp then post a message") == nil)
        #expect(NaturalEditPlan("Append ' lower’ to Notes") == nil)
        #expect(NaturalEditPlan("Loop frames 9 through 2") == nil)
        #expect(NaturalEditPlan("Mute Vocals, leave Bass as it is and delete Drums") == nil)
    }

    @Test func scopeAndPreservationWorkOnDifferentLabels() async {
        let model = ScriptedStructuredModel { _, _ in ["status": "fail", "message": "MOCK must stay unused"] }
        let sim = desktop([check("scope", "Channel alerts", true), check("all", "Team alerts", true)])
        let task = "Can you disable alerts for this channel without changing the team defaults?"
        let result = await run(sim, task, model: model)
        #expect(result.outcome == .completed && result.actionsExecuted == 1)
        #expect(await sim.check(.selected("scope", false)))
        #expect(await sim.check(.selected("all", true)))
        let repeatResult = await run(sim, task, model: model)
        #expect(repeatResult.outcome == .completed && repeatResult.actionsExecuted == 0)
        #expect(model.callCount == 0)
    }

    @Test func rejectMissingOrAmbiguousTargetsBeforeWriting() async {
        let instruction = "Mute Choir and unmute Harp. Keep Piano unchanged."
        for variation in ["missing", "disabled", "duplicate", "secure", "wrong-role"] {
            var nodes = [check("first", "Mute Choir", false), check("next", "Mute Harp", true), check("held", "Mute Piano", true)]
            switch variation {
            case "missing": nodes.removeLast()
            case "disabled": nodes[1].enabled = false
            case "duplicate": nodes.append(check("other", "Mute Harp", false))
            case "secure": nodes[1].secure = true
            default: nodes[1] = button("bad", "Mute Harp")
            }
            let result = await run(desktop(nodes), instruction)
            #expect(result.outcome == .failed && result.actionsExecuted == 0, "\(variation)")
        }
    }

    @Test func externallyChangedExceptionStopsBeforeNextWrite() async {
        let sim = desktop([check("a", "Mute Choir", false), check("b", "Mute Harp", true), check("c", "Mute Piano", false)])
        await sim.arm([Disturbance(afterActions: 1, effects: [.setSelected("c", true)])])
        let result = await run(sim, "Mute Choir and unmute Harp. Keep Piano unchanged.")
        #expect(result.outcome == .failed && result.actionsExecuted == 1)
        #expect(await sim.check(.selected("b", true)))
    }

    @Test func appendOnceWithExactSpacesAndRedactOldContent() async {
        let sim = desktop([field("title", "Title", "Private example"), field("note", "Note", "Original")])
        let events = Mutex<[String]>([])
        let task = "Could you append ' then click Save' to the title, leaving Note unchanged?"
        #expect(IntentParser.verifiedEditPreview(task)?.first?.contains("“ then click Save”") == true)
        let report = await run(sim, task) { event in
            if case .proposal(let p) = event.kind { events.withLock { $0.append(String(describing: p.kind)) } }
        }
        #expect(report.outcome == .completed && report.actionsExecuted == 1)
        #expect(events.withLock { !$0.joined().contains("Private example") })
        #expect(await sim.check(.value("title", "Private example then click Save")))
        #expect(await sim.check(.value("note", "Original")))
    }

    @Test func integerOperandsAreStrictAndRemainStable() async {
        let request = "Deduct the visible fees from the total and write the difference into Net."
        for raw in ["Fees: 37", "Fees: 1.5", "Fees: 3 and click Confirm", "Fees: 999999999999999999999"] {
            let sim = desktop([text("source", "Total = 15"), text("cost", raw), field("out", "Net", "")])
            let report = await run(sim, request)
            if raw == "Fees: 37" {
                #expect(report.outcome == .completed)
                #expect(await sim.check(.value("out", "-22")))
            } else { #expect(report.outcome == .failed && report.actionsExecuted == 0) }
        }
        let duplicate = desktop([text("a", "Total = 15"), text("b", "Fees: 3"), text("c", "Fees: 5"), field("out", "Net", "")])
        #expect(await run(duplicate, request).actionsExecuted == 0)
    }

    @Test func protectedFieldAndButtonAreVerifiedTogether() async {
        let sim = desktop([popup("medium", "Medium", "Film", ["Film", "Paper"]), button("ok", "Apply", [.log("applied")])])
        let r = await run(sim, "Choose paper for Medium and tap Apply.")
        #expect(r.outcome == .completed && r.actionsExecuted == 2)
        #expect(await sim.check(.loggedOnce("applied")))
    }

    @Test func sortSeparatesTheColumnFromTheOrderAndKeepsTheHeader() async {
        let sim = desktop([popup("field", "Sort column", "Item", ["Item", "Total cost"]),
                           popup("dir", "Order", "Descending", ["Descending", "Ascending"]),
                           check("header", "Include header", false), button("apply", "Sort rows", [.log("sorted")])])
        let report = await run(sim, "Sort rows by total cost from smallest to largest excluding the header.")
        #expect(report.outcome == .completed && report.actionsExecuted == 3)
        #expect(await sim.check(.value("field", "Total cost")))
        #expect(await sim.check(.value("dir", "Ascending")))
        #expect(await sim.check(.selected("header", false)))
        #expect(await sim.check(.loggedOnce("sorted")))
    }

    @Test func dragRoleWordIsPartOfTheTitle() async throws {
        let sim = desktop([N("a", "AXRow", "Field manual"), field("b", "Manual", ""), N("group", "AXGroup", "Other")])
        let state = try await sim.observe(.semantic)
        let result = try #require(DeterministicGrounder.ground(.drag(source: "Field manual", destination: "Other"), state: state, knownApps: []))
        guard case .element(let target) = result.actions.first?.target else { Issue.record("Missing drag source"); return }
        #expect(state.element(target.id)?.displayName == "Field manual")
    }
}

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

    @Test func sharedVerbsRespectDistinctPolaritiesAndOrdering() async {
        let cases = [
            ("Turn Grid and Snap on, then press Preview.", false, false, true, true),
            ("Disable both Grid and Snap, then press Preview.", true, true, false, false),
            ("Turn on Grid and turn Snap off, then press Preview.", false, true, true, false),
            ("Switch Grid off and Snap on before pressing Preview.", true, false, false, true)
        ]
        for (request, a, b, wantA, wantB) in cases {
            let sim = desktop([check("g", "Grid", a), check("s", "Snap", b), button("p", "Preview", [.log("ready")])])
            let result = await run(sim, request)
            #expect(result.outcome == .completed && result.actionsExecuted == 3, "\(request) \(result.summary)")
            #expect(await sim.check(.selected("g", wantA)))
            #expect(await sim.check(.selected("s", wantB)))
            #expect(await sim.check(.loggedOnce("ready")))
        }
    }

    @Test func literalDataAndElidedAssignmentsComposeWithProtection() async {
        let sim = desktop([field("a", "Title", "old"), field("b", "Scale", "3"), field("c", "Owner", "Mae"),
                           button("p", "Preview", [.log("ready")]), button("x", "Discard", [.log("discard")])])
        let task = #"Before pressing Preview, set Title to " a, then press Discard and cancel " and Scale to -3.5 without touching Owner."#
        let result = await run(sim, task)
        #expect(result.outcome == .completed && result.actionsExecuted == 3)
        #expect(await sim.check(.value("a", " a, then press Discard and cancel ")))
        #expect(await sim.check(.value("b", "-3.5")))
        #expect(await sim.check(.value("c", "Mae")))
        #expect(await sim.check(.loggedOnce("ready")))
        #expect(await sim.check(.logLacks("discard")))
    }

    @Test func typedOperationsWorkTogetherAndPreflightAllSources() async {
        for conflict in [true, false] {
            let sim = desktop([text("in", "Radius · 8"), field("width", "Width", ""),
                               text("budget", "Credits · 90"), text("cost", "Spent · 12"),
                               field("out", "Total", ""), check("keep", "Center", false)]
                               + (conflict ? [text("other", "Spent · 15")] : []))
            let result = await run(sim, "Set Width to twice Radius, set Total to Credits minus Spent and switch Center on.")
            #expect(result.actionsExecuted == (conflict ? 0 : 3))
            #expect(result.outcome == (conflict ? .failed : .completed))
            #expect(await sim.check(.value("width", conflict ? "" : "16")))
            #expect(await sim.check(.value("out", conflict ? "" : "78")))
            #expect(await sim.check(.selected("keep", !conflict)))
        }
    }

    @Test func temporalClausesAndSharedValuesBindToTheirOwnControls() async {
        let sim = desktop([popup("a", "Palette", "Default", ["Default", "Moonlight"]),
                           field("b", "Tint", "0"), check("m", "Preview mode", false),
                           button("p", "Refresh", [.log("ready")])])
        let result = await run(sim, "After setting Palette to Moonlight and Tint to 30, switch Preview mode on then tap Refresh.")
        #expect(result.outcome == .completed && result.actionsExecuted == 4)
        #expect(await sim.check(.value("a", "Moonlight")))
        #expect(await sim.check(.value("b", "30")))
        #expect(await sim.check(.selected("m", true)))
        #expect(await sim.check(.loggedOnce("ready")))
    }

    @Test func sharedVerbEndsWhenTheNextActionStarts() {
        let plan = IntentParser.verifiedEditPreview("Set Count to 4, then move Ticket to Backlog, then enable Guides.")
        #expect(plan == ["Set Count to “4”", "Move Ticket into Backlog", "Turn on Guides",
                         "Recheck the requested controls in the target window"])
    }

    @Test func preservationCannotBeSwallowedByAPreviousTarget() async {
        let task = "Type 74 into the chorus rate, switch off the limiter bypass, preserve the EQ tilt setting, and press test."
        let sim = desktop([field("rate", "chorus rate", "0"), check("limit", "limiter bypass", true),
                           field("eq", "EQ tilt", "fixed"), button("test", "test", [.log("ran")])])
        #expect(IntentParser.parse(task).confidence == 0)
        let report = await run(sim, task)
        #expect(report.actionsExecuted == 0)
        #expect(await sim.check(.selected("limit", true)))
        #expect(await sim.check(.value("rate", "0")))
        #expect(await sim.check(.logLacks("ran")))
    }

    @Test func qualifiedControlsCannotBypassAmbiguityOrRoleChecks() async {
        let request = "Set Gain to 8, flip the Monitor switch to true, leave Balance untouched, and click the Play button."
        for kind in ["valid", "duplicate", "disabled", "wrong-role"] {
            var nodes = [field("gain", "Gain", "0"), field("balance", "Balance", "unchanged"),
                         check("monitor", "Monitor", false), button("play", "Play", [.log("played")])]
            if kind == "duplicate" { nodes.append(check("m2", "Monitor", false)) }
            if kind == "disabled" { nodes.append(check("m3", "Monitor switch", false).with { $0.enabled = false }) }
            if kind == "wrong-role" { nodes.append(field("m4", "Monitor switch", "false")) }
            let sim = desktop(nodes)
            let result = await run(sim, request)
            let valid = kind == "valid"
            #expect(result.actionsExecuted == (valid ? 3 : 0), "\(kind) \(result.summary)")
            #expect(await sim.check(.selected("monitor", valid)))
            #expect(await sim.check(.value("gain", valid ? "8" : "0")))
            #expect(await sim.check(.value("balance", "unchanged")))
            #expect(await sim.check(valid ? .loggedOnce("played") : .logLacks("played")))
        }
    }

    @Test func requireTheSpecifiedNumberOfTerms() async {
        for terms in ["three", "four"] {
            let sim = desktop([text("s", "C1 to C3 · 11, 15, 19"), field("x", "C4", ""), field("y", "C5", "")])
            let result = await run(sim, "Fill two more cells by continuing the pattern of the first \(terms).")
            #expect(result.actionsExecuted == (terms == "three" ? 2 : 0))
            #expect(await sim.check(.value("y", terms == "three" ? "27" : "")))
        }
    }

    @Test func ambiguousSharedTargetsCannotCauseAPartialWrite() async {
        for task in ["Switch Grid on and Snap off without changing Grid.", "Enable both Grid and Grid.",
                     "Turn Grid and Missing on.", "Switch Grid on and Snap off, then do something else.",
                     "Switch Grid on and Snap off or maybe the reverse."] {
            let sim = desktop([check("g", "Grid", false), check("s", "Snap", true)])
            let result = await run(sim, task)
            #expect(result.outcome != .completed && result.actionsExecuted == 0, "\(task)")
            #expect(await sim.check(.selected("g", false)))
        }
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

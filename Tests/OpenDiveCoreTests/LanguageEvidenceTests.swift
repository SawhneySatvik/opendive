import Foundation
import Testing
@testable import OpenDiveCore

/// MOCK strategies with independent, synthetic AX fixtures. No model or Mac connection.
@Suite("Requested state and independent evidence")
struct LanguageEvidenceTests {
    private func desktop(_ nodes: [SimNode]) -> SimDesktop {
        let window = SimWindow("workspace", title: "Review", nodes: nodes)
        let app = SimApp("Studio", bundleID: "sample.studio", pid: 809, windows: [window])
        return SimDesktop(apps: [app], frontmost: app.name)
    }

    private func run(_ sim: SimDesktop, _ request: String, _ batch: [JSONValue]? = nil) async -> TaskReport {
        let auth = CancellationAuthority()
        auth.grant()
        let agent = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                                 authority: auth, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]))
        let spec = TaskSpec(instruction: request, maxSteps: 6)
        guard let batch else { return await agent.run(task: spec, strategy: DeterministicStrategy()) }
        let model = ScriptedStructuredModel { _, i in
            if i == 1 && !batch.isEmpty { return ["status": "continue", "actions": .array(batch)] }
            return ["status": "done", "message": "MOCK success claim", "actions": []]
        }
        let strategy = StructuredAgentStrategy(model: model, mode: .semantic, route: .semanticLocal)
        return await agent.run(task: spec, strategy: strategy)
    }

    @Test func desiredValuesMixWithPreservedAndCommittedControls() async {
        let sim = desktop([field("gain", "Gain", "0"), check("monitor", "Monitor", false),
                           field("project", "Project", "Orchard"), button("ok", "Preview", [.log("preview")])])
        let report = await run(sim, "I'd like Gain at -2.75 and Monitor should be enabled. Keep Project the same, then press Preview.")
        #expect(report.outcome == .completed && report.modelCalls == 0)
        #expect(await sim.check(.value("gain", "-2.75")))
        #expect(await sim.check(.selected("monitor", true)))
        #expect(await sim.check(.value("project", "Orchard")))
        #expect(await sim.check(.loggedOnce("preview")))
    }

    @Test func aliasOrderDoesNotChangeWhatIsProtected() async {
        for request in ["Show a secondary clock in Berlin and keep Madrid as the primary city.",
                        "Preserve my departure time then exchange the stations."] {
            let sim = desktop([field("city", "Primary city", "Lisbon"), check("other", "Second time zone", false),
                               popup("change", "Secondary city", "Rome", ["Rome", "Berlin"]),
                               field("when", "Departure", "09:12"), button("swap", "Swap stations", [.log("swap")])])
            let report = await run(sim, request)
            if request.hasPrefix("Show") {
                #expect(report.outcome == .failed && report.actionsExecuted == 0)
                #expect(await sim.check(.selected("other", false)))
            } else {
                #expect(report.outcome == .completed)
                #expect(await sim.check(.loggedOnce("swap")))
                #expect(await sim.check(.value("when", "09:12")))
            }
        }
    }

    @Test func unresolvedOrContradictoryClausesCannotWrite() async {
        for request in ["I need Size at 5 and maybe Color at Blue", "Size should be 7 then do something",
                        "Size should be 5 or 8", "Size should be 8. Size should be 9",
                        "Size should be 8 and keep Size as is", "Size should be 8 and Unknown should be 4"] {
            let sim = desktop([field("size", "Size", "0")])
            let report = await run(sim, request)
            #expect(report.outcome != .completed && report.actionsExecuted == 0, "\(request)")
            #expect(await sim.check(.value("size", "0")))
        }
    }

    @Test func interruptedOrWrongCommitCannotPassWithModelClaim() async throws {
        for premature in [true, false] {
            let sim = desktop([field("name", "Name", "A"), button("commit", "Preview", [.log("preview")])])
            let state = try await sim.observe(.semantic)
            let key = try #require(state.elements.first { $0.displayName == "Name" }?.ordinal)
            let button = try #require(state.elements.first { $0.displayName == "Preview" }?.ordinal)
            let press: JSONValue = ["action": "press", "element": .number(Double(button))]
            let set: JSONValue = ["action": "set_value", "element": .number(Double(key)), "text": "B"]
            let report = await run(sim, "Set Name to \"B\" then click Preview", premature ? [press, set] : [set])
            #expect(report.outcome == .failed && report.verificationFailures > 0)
            #expect(await sim.check(.logLacks("preview")))
        }
    }

    @Test func laterWriteUndoingEarlierEditInvalidatesReadback() async throws {
        let one = check("a", "Green", false)
        let two = check("b", "Blue", true)
        two.onPress = [.setSelected("a", false)]
        let sim = desktop([one, two])
        let report = await run(sim, "Turn on Green, then turn off Blue")
        #expect(report.outcome == .failed && report.verificationFailures > 0)
        #expect(report.actionsExecuted == 2)
    }

    @Test func noActionOrFocusAloneDoesNotVerifyUnknownChange() async throws {
        for focus in [true, false] {
            let sim = desktop([field("x", "Level", "42")])
            let state = try await sim.observe(.semantic)
            let id = try #require(state.elements.first?.ordinal)
            let report = await run(sim, "Make the sound quieter.", focus ? [["action": "focus", "element": .number(Double(id))]] : [])
            #expect(report.outcome == .failed && report.verificationFailures > 0)
        }
    }
}

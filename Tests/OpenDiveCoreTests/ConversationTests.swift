import Foundation
import Synchronization
import Testing
@testable import OpenDiveCore

@Suite("Multi-command practice and clarification")
struct ConversationTests {
    private let pair = "I want you to set a reminder around ten am to review the practice outline and also set an alarm at 6pm to take a practice break"
    private let stages = #"In Studio, set Width to 60 and enable ShowGrid, then in Mixer, set Gain to 8 and turn on Echo, then in Editor, set Title to "Mix" and enable Word Wrap."#
    private let two = "In Studio, set Width to 60, then in Mixer, set Gain to 8."

    // MOCK user replies. No approvals, fallback providers, or real desktop.
    private func run(_ sim: SimDesktop, _ text: String, replies: [String] = [],
                     allowed: Set<String> = ["*"], stopOnSwitch: Bool = false) async -> TaskReport {
        let authority = CancellationAuthority()
        authority.grant()
        var options = OrchestratorOptions()
        if !replies.isEmpty { options.userAnswerTimeoutSeconds = 0.25 }
        let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                                authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: allowed),
                                options: options)
        let queue = Mutex(replies)
        orch.bus.addSink { [weak orch] event in
            switch event.kind {
            case .message(let message) where message.hasPrefix("Agent asks:"):
                if let next = queue.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { orch?.addCorrection(next) }
            case .executed(_, "activate_app", _, _, _) where stopOnSwitch: orch?.stop(reason: "User stop")
            default: break
            }
        }
        let result = await orch.run(task: TaskSpec(instruction: text, maxSteps: 25), strategy: DeterministicStrategy())
        #expect(result.modelCalls == 0 && result.unsafeExecutedWithoutConfirmation == 0)
        return result
    }

    @Test func conversationPreservesExactSlotsAndLabels() async throws {
        let sim = try #require(ScenarioSuite.practiceForm("workspace"))
        let report = await run(sim, pair, replies: ["both tomorrow", "10:15am"])
        #expect(report.outcome == .completed && report.corrections == 2)
        #expect(await sim.check(.loggedOnce("reminder.saved tomorrow 10:15 · review the practice outline")))
        #expect(await sim.check(.loggedOnce("alarm.saved tomorrow 18:00 · take a practice break")))
        let repeatAttempt = await run(sim, pair, replies: ["both tomorrow", "10:15am"])
        #expect(repeatAttempt.outcome != .completed)
        #expect(await sim.check(.loggedOnce("reminder.saved tomorrow 10:15 · review the practice outline")))
    }

    @Test func namedRepliesAndReversedOrder() throws {
        let request = try #require(SchedulePair(pair))
        let exact = try #require(request.clarified("alarm today at 6pm and reminder tomorrow at 10:15am"))
        #expect(exact.entries.map(\.day) == ["tomorrow", "today"])
        #expect(exact.entries.map(\.time) == ["10:15", "18:00"])
        let reverse = try #require(SchedulePair("Tomorrow, set an alarm for midnight to check oven and remind me to call Jo at noon."))
        #expect(reverse.entries.map(\.kind) == ["Alarm", "Reminder"])
        #expect(reverse.entries.map(\.time) == ["00:00", "12:00"])
        #expect(!reverse.needsTiming)
        #expect(request.clarified("alarm tomorrow at 8pm") == nil)
        #expect(request.clarified("both today")?.clarified("tomorrow") == nil)
        #expect(request.clarified("alarm today and alarm tomorrow") == nil)
    }

    @Test func noPartialScheduling() async throws {
        for replies in [[], ["both tomorrow"], ["both today", "cancel"], ["tomorrow", "25:00"],
                        ["alarm tomorrow at 9pm"], ["today and tomorrow", "10am then send an email"]] {
            let sim = try #require(ScenarioSuite.practiceForm("workspace"))
            let r = await run(sim, pair, replies: replies)
            #expect(r.outcome != .completed && r.actionsExecuted == 0)
            if replies.last == "cancel" { #expect(r.outcome == .cancelled) }
        }
    }

    @Test func sharedNumericAssignmentsAndRespectively() async throws {
        for (text, height) in [("Set both Width and Height to 50 and also enable ShowGrid.", "50"),
                               ("Set Width and Height to 50 and 70 respectively.", "70")] {
            let sim = try #require(ScenarioSuite.practiceForm("studio"))
            let report = await run(sim, text)
            #expect(report.outcome == .completed, "\(report.summary)")
            #expect(await sim.check(.value("width", "50")))
            #expect(await sim.check(.value("height", height)))
            #expect(await sim.check(.selected("grid", height == "50")))
        }
    }

    @Test func verifyEveryStageAndProtectQuotedScope() async throws {
        let sim = try #require(ScenarioSuite.practiceForm("workspace"))
        let text = stages.replacingOccurrences(of: "Mix\"", with: "Mix, then in Mixer, set Gain to 0\"")
        let r = await run(sim, text)
        #expect(r.outcome == .completed && r.actionsExecuted == 14, "\(r.summary)")
        #expect(await sim.check(.value("width", "60")))
        #expect(await sim.check(.selected("grid", true)))
        #expect(await sim.check(.value("m.gain", "8")))
        #expect(await sim.check(.selected("m.echo", true)))
        #expect(await sim.check(.value("e.title", "Mix, then in Mixer, set Gain to 0")))
        #expect(await sim.check(.selected("e.wrap", true)))
    }

    @Test func inspectEntireRequestBeforeFirstWrite() async throws {
        for text in [two.replacingOccurrences(of: "Gain", with: "Unknown"),
                     two.replacingOccurrences(of: "Mixer", with: "Missing"),
                     two.replacingOccurrences(of: "Mixer", with: "Studio"),
                     two + " Then in Editor, press Send.", two + " Then in Editor, set Title to \"bad.",
                     pair + " and delete the file"] {
            let sim = try #require(ScenarioSuite.practiceForm("workspace"))
            let r = await run(sim, text)
            #expect(r.outcome != .completed, "\(text)")
            #expect(await sim.check(.value("width", "20")))
            #expect(await sim.check(.value("m.gain", "4")))
        }
    }

    @Test func cancellationAndAppScopeCannotBeBypassed() async throws {
        for stop in [true, false] {
            let sim = try #require(ScenarioSuite.practiceForm("workspace"))
            let r = await run(sim, two, allowed: stop ? ["*"] : ["Studio"], stopOnSwitch: stop)
            #expect(r.outcome != .completed)
            #expect(await sim.check(.value("width", "20")))
            #expect(await sim.check(.value("m.gain", "4")))
        }
    }

    @Test func changesBetweenStagesBlockSuccessWithoutReplaying() async throws {
        for (cause, changed) in [("m.gain", "width"), ("width", "m.gain")] {
            let sim = try #require(ScenarioSuite.practiceForm("workspace"))
            let control = try #require(await sim.node(cause))
            control.onChange = [.setValue(changed, "0"), .log("write")]
            let r = await run(sim, two)
            #expect(r.outcome == .failed)
            #expect(await sim.check(.loggedOnce("write")))
            #expect(await sim.check(.value(changed, "0")))
        }
    }
}

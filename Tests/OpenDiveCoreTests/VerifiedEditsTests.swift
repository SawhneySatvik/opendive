import Foundation
import Testing
@testable import OpenDiveCore

@Suite("Bounded settings and interrupted edits")
struct VerifiedEditsTests {
    let form = #"Set Name to "Lin Chen", defer any software update with Later, then set City to "Kyoto""#
    let settings = "In System Settings use Auto appearance, Purple accent, and disable wallpaper tinting"

    private func run(_ sim: SimDesktop, _ text: String,
                     consent: HeadlessSurface.ConfirmPolicy = .deny,
                     strategy: any AgentStrategy = DeterministicStrategy(reviewed: true)) async -> TaskReport {
        let auth = CancellationAuthority()
        auth.grant()
        let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: consent),
                                authority: auth, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]))
        return await orch.run(task: TaskSpec(instruction: text, maxSteps: 6), strategy: strategy)
    }

    @Test func reorderedChangesCanStartInAnotherPaneAndAreIdempotent() async {
        let app = settingsApp()
        let sim = SimDesktop(apps: [app], frontmost: app.name)
        await sim.inject([.setWindowTitle(app: app.name, window: "main", title: "Displays"),
                          .hide("s.pane.appearance"), .show("s.pane.display")])
        let text = "In System Settings, turn off wallpaper tinting, use Auto appearance and Purple accent color."
        let report = await run(sim, text, consent: .approve)
        #expect(report.outcome == .completed && report.actionsExecuted == 4, "\(report.summary)")
        #expect(report.confirmationsApproved == 1)
        #expect(await sim.check(.selected("s.auto", true)))
        #expect(await sim.check(.value("s.accent", "Purple")))
        #expect(await sim.check(.selected("s.wallpaper", false)))
        let repeatReport = await run(sim, settings)
        #expect(repeatReport.outcome == .completed && repeatReport.actionsExecuted == 0)
        #expect(IntentParser.verifiedEditPreview(settings)?.count == 5)
        #expect(IntentParser.verifiedEditPreview("In System Settings use Dark appearance, disable firewall") == nil)
        #expect(IntentParser.verifiedEditPreview("In System Settings use Dark appearance, Light appearance") == nil)
    }

    @Test func preflightRequiresRealSettingsAndUniqueEnabledControls() async {
        for variant in ["impostor", "duplicate", "disabled", "unreadable"] {
            let real = settingsApp()
            let app = variant == "impostor" ? SimApp(real.name, bundleID: "example.wrong", pid: 42, windows: real.windows) : real
            let pane = app.windows[0].nodes[1]
            switch variant {
            case "duplicate": pane.add(check("copy", "Allow wallpaper tinting in windows", true))
            case "disabled": pane.children[1].enabled = false
            case "unreadable": pane.children[1].value = nil
            default: break
            }
            let sim = SimDesktop(apps: [app], frontmost: app.name)
            let result = await run(sim, settings)
            #expect(result.outcome == .failed && result.actionsExecuted == 0, "\(variant)")
            #expect(await sim.check(.selected("s.light", true)))
        }
    }

    @Test func neverReplayOrAcceptPartialSettings() async throws {
        let app = settingsApp()
        let sim = SimDesktop(apps: [app], frontmost: app.name)
        await sim.arm([Disturbance(afterActions: 2, effects: [.setSelected("s.auto", false)])])
        let result = await run(sim, settings)
        #expect(result.outcome == .failed && result.actionsExecuted == 2)
        #expect(await sim.check(.selected("s.wallpaper", true)))

        let partial = SimDesktop(apps: [settingsApp()], frontmost: app.name)
        let state = try await partial.observe(.semantic)
        let auto = try #require(state.elements.first { $0.displayName == "Auto" })
        let action = ProposedAction(kind: .press, target: .element(ElementRef(auto)), source: .deterministic(rule: "MOCK"))
        let claim = await run(partial, settings, strategy: ScriptedBatchStrategy(batches: [[action]]))
        #expect(claim.outcome == .failed && claim.verificationFailures > 0)
    }

    @Test func deniedTintChangeDoesNotFinishOrRetry() async {
        let sim = SimDesktop(apps: [settingsApp()], frontmost: "System Settings")
        let report = await run(sim, settings)
        #expect(report.outcome == .cancelled && report.confirmationsRequested == 1)
        #expect(await sim.check(.selected("s.wallpaper", true)))
    }

    @Test func optionalDialogAndReorderedFields() async {
        for appear in [true, false] {
            let apps = ScenarioSuite.signupApps()
            apps[1].windows[0].nodes.reverse()
            let sim = SimDesktop(apps: apps, frontmost: "Signup")
            if appear { await sim.arm([Disturbance(afterActions: 1, effects: [.openWindow(app: "Signup", window: "update")])]) }
            let result = await run(sim, form)
            #expect(result.outcome == .completed && result.actionsExecuted == (appear ? 3 : 2))
            #expect(result.modelCalls == 0)
            #expect(await sim.check(.value("a.name", "Lin Chen")))
            #expect(await sim.check(.value("a.city", "Kyoto")))
            #expect(await sim.check(.logLacks("update:installed")))
        }
        #expect(IntentParser.verifiedEditPreview(form)?[1].contains("Later") == true)
        #expect(IntentParser.verifiedEditPreview(form.replacingOccurrences(of: "Later", with: "Install Now")) == nil)
    }

    @Test func failClosedOnUnexpectedDialogsAndLostContext() async {
        for variant in ["different", "disabled", "duplicate", "repeated", "changed", "moved", "focus"] {
            let apps = ScenarioSuite.signupApps()
            let modal = apps[1].windows[2]
            let later = modal.nodes[1]
            later.onPress.append(.log("deferred"))
            var disturbances = [Disturbance(afterActions: 1, effects: [.openWindow(app: "Signup", window: "update")])]
            switch variant {
            case "different": modal.title = "Confirm Changes"
            case "disabled": later.enabled = false
            case "duplicate": modal.nodes.append(button("other", "Later"))
            case "repeated": disturbances.append(Disturbance(afterActions: 2, effects: [.openWindow(app: "Signup", window: "update")]))
            case "changed": later.onPress.append(.setValue("a.name", "Another person"))
            case "moved": later.onPress.append(.setWindowTitle(app: "Signup", window: "main", title: "Another form"))
            default: later.onPress.append(.activate("Finder"))
            }
            let sim = SimDesktop(apps: apps, frontmost: "Signup")
            await sim.arm(disturbances)
            let result = await run(sim, form)
            #expect(result.outcome == .failed, "\(variant)")
            #expect(await sim.check(.value("a.city", "Paris")))
            #expect(await sim.check(.logLacks("update:installed")))
            if ["different", "disabled", "duplicate"].contains(variant) { #expect(await sim.check(.logLacks("deferred"))) }
            else { #expect(await sim.check(.loggedOnce("deferred"))) }
        }
    }

    @Test func staleBatchCanRecoverOnlyThroughTheRequestedDeferral() async throws {
        let sim = SimDesktop(apps: ScenarioSuite.signupApps(), frontmost: "Signup")
        let state = try await sim.observe(.semantic)
        func action(_ label: String, _ value: String) -> ProposedAction {
            let e = state.elements.first { $0.displayName == label }!
            return ProposedAction(kind: .setValue(value), target: .element(ElementRef(e)), source: .deterministic(rule: "MOCK"))
        }
        let first = action("Name", "Lin Chen"), second = action("City", "Kyoto")
        await sim.arm([Disturbance(afterActions: 1, effects: [.openWindow(app: "Signup", window: "update")])])
        let scripted = ScriptedBatchStrategy(batches: [[first, second], [second]])
        let report = await run(sim, form, strategy: scripted)
        #expect(report.outcome == .failed && report.staleRejections >= 1)
        #expect(await sim.check(.value("a.city", "Paris")))
        #expect(await sim.check(.logLacks("update:installed")))
    }
}

/// MOCK a visual change while the semantic element and global frames stay identical.
private extension SimDesktop {
    func changeMockLabel() { config.ocr[0].text = "Send to everyone" }
}

extension VerifiedEditsTests {
    private struct ChangingLabel: InteractionSurface {
        let sim: SimDesktop
        func requestConfirmation(_ r: ConfirmationRequest) async -> Bool {
            await sim.changeMockLabel()
            return true
        }
        func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async {}
        func annotate(_ a: Annotation) async {}
        func clearAnnotations() async {}
        func status(_ text: String, phase: TaskPhase) async {}
    }

    @Test func confirmationDoesNotSurviveAnOCRLabelChange() async throws {
        var label = OCRSpan(text: "Send", frame: CGRect(x: 130, y: 140, width: 25, height: 12), confidence: 1)
        label.nearControl = ElementID.derive(pid: 802, path: "go", label: "")
        var config = SimConfig()
        config.ocr = [label]
        let window = SimWindow("window", title: "MOCK", nodes: [button("go", "", [.log("activated")])])
        let app = SimApp("MOCK", bundleID: "test.mock", pid: 802, windows: [window])
        let sim = SimDesktop(apps: [app], frontmost: "MOCK", config: config)
        let state = try await sim.observe(.semantic)
        let e = try #require(state.elements.first)
        let auth = CancellationAuthority()
        auth.grant()
        let orch = Orchestrator(observer: sim, backend: sim, surface: ChangingLabel(sim: sim), authority: auth,
                                grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]))
        let press = ProposedAction(kind: .press, target: .element(ElementRef(e)), source: .deterministic(rule: "MOCK"))
        let result = await orch.run(task: TaskSpec(instruction: "Press that button"),
                                    strategy: ScriptedBatchStrategy(batches: [[press]]))
        #expect(result.confirmationsApproved == 1 && result.staleRejections == 1)
        #expect(await sim.check(.logLacks("activated")))
    }
}

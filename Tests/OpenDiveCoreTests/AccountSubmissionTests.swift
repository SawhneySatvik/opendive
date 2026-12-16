import Foundation
import Testing
@testable import OpenDiveCore

@Suite("Signup submission evidence")
struct AccountSubmissionTests {
    let command = #"Create an account named "Asha Li" with email "asha@example.test""#
    let grant = SessionGrant(mode: .autonomous, allowedApps: ["*"])

    func run(_ sim: SimDesktop, _ text: String, _ strategy: any AgentStrategy = DeterministicStrategy(),
             surface: any InteractionSurface = HeadlessSurface(confirmPolicy: .approve)) async -> TaskReport {
        let authority = CancellationAuthority()
        authority.grant()
        let runner = Orchestrator(observer: sim, backend: sim, surface: surface, authority: authority, grant: grant)
        return await runner.run(task: TaskSpec(instruction: text, maxSteps: 8), strategy: strategy)
    }

    @Test func newValuesAndReorderedFieldsStillRequireConsentAndAReceipt() async {
        let text = "Fill the signup form for Asha Li (asha@example.test), country Japan, subscribe to the newsletter, then create the account"
        for consent in [HeadlessSurface.ConfirmPolicy.approve, .deny] {
            let apps = ScenarioSuite.signupApps(validating: true)
            apps[1].windows[0].nodes.reverse()
            let sim = SimDesktop(apps: apps, frontmost: "Signup")
            let result = await run(sim, text, surface: HeadlessSurface(confirmPolicy: consent))
            #expect(result.modelCalls == 0)
            if consent == .approve {
                #expect(result.outcome == .completed && result.confirmationsApproved >= 1)
                #expect(await sim.check(.loggedOnce("account:created")))
                #expect(await sim.check(.visible("a.receipt", true)))
                #expect(await sim.check(.value("a.country", "Japan")))
                #expect(await sim.check(.selected("a.news", true)))
            } else {
                #expect(result.outcome == .cancelled)
                #expect(await sim.check(.logLacks("account:created")))
            }
        }
    }

    @Test func optionalNewsletterStaysOffAndFillOnlyDoesNotSubmit() async throws {
        let signup = SimDesktop(apps: ScenarioSuite.signupApps(validating: true), frontmost: "Signup")
        let result = await run(signup, "Fill the signup form for Ana (ana@example.test), country Canada, then create the account")
        #expect(result.outcome == .completed && result.confirmationsApproved == 1)
        #expect(await signup.check(.value("a.country", "Canada")))
        #expect(await signup.check(.selected("a.news", false)))

        let other = SimDesktop(apps: ScenarioSuite.signupApps(), frontmost: "Signup")
        let state = try await other.observe(.semantic)
        for text in ["Do not " + command, command + " but wait before submitting", "Is Create Account enabled?"] {
            #expect(AccountSubmission(text, initial: state) == nil)
        }
        let filled = await run(other, #"Set Name to "Ana" and set Email to "ana@example.test""#)
        #expect(filled.outcome == .completed)
        #expect(await other.check(.value("a.email", "ana@example.test")))
        #expect(await other.check(.logLacks("account:created")))
    }

    @Test func staleOrMissingReceiptNeverPassesOrReplays() async {
        for variant in ["stale", "missing", "blocked", "ambiguous", "secure", "unreadable", "edit", "prefilled", "delayed"] {
            let apps = ScenarioSuite.signupApps(validating: true)
            let window = apps[1].windows[0]
            func node(_ key: String) -> SimNode { window.nodes.first { $0.key == key }! }
            switch variant {
            case "stale": node("a.receipt").visible = true
            case "missing": node("a.create").onPress = [.log("account:created")]
            case "blocked": node("a.email").onChange = []
            case "ambiguous": window.nodes.append(field("extra", "Email", ""))
            case "secure": node("a.email").secure = true
            case "unreadable": node("a.name").value = nil
            case "prefilled": node("a.email").value = "other@example.test"
            case "edit": node("a.email").onChange.append(.setValue("a.name", "Other"))
            default: node("a.create").onPress = [.log("account:created"), .after(ms: 270, [.show("a.receipt")])]
            }
            let sim = SimDesktop(apps: apps, frontmost: "Signup")
            let r = await run(sim, command)
            #expect((r.outcome == .completed) == (variant == "delayed"), "\(variant) \(r.summary)")
            if ["missing", "delayed"].contains(variant) { #expect(await sim.check(.loggedOnce("account:created"))) }
            else { #expect(await sim.check(.logLacks("account:created"))) }
        }
    }

    /// MOCK consent surface emulates a concurrent edit while the user reviews.
    private struct ChangingForm: InteractionSurface {
        let sim: SimDesktop
        func requestConfirmation(_ r: ConfirmationRequest) async -> Bool {
            await sim.inject([.setValue("a.email", "other@example.test")])
            return true
        }
        func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async {}
        func annotate(_ a: Annotation) async {}
        func clearAnnotations() async {}
        func status(_ text: String, phase: TaskPhase) async {}
    }

    @Test func freshFieldCheckAfterConsent() async {
        let sim = SimDesktop(apps: ScenarioSuite.signupApps(), frontmost: "Signup")
        let r = await run(sim, command, surface: ChangingForm(sim: sim))
        #expect(r.confirmationsApproved == 1 && r.outcome == .failed)
        #expect(await sim.check(.logLacks("account:created")))
    }

    @Test func prematureDoneReturnAndDuplicateSubmissionsAreRejected() async throws {
        for variant in ["claim", "submit", "return", "duplicate", "valid"] {
            let sim = SimDesktop(apps: ScenarioSuite.signupApps(), frontmost: "Signup")
            let snapshot = try await sim.observe(.semantic)
            func action(_ label: String, _ kind: ActionKind) -> ProposedAction {
                let e = snapshot.elements.first { $0.displayName == label }!
                return ProposedAction(kind: kind, target: .element(ElementRef(e)), source: .deterministic(rule: "MOCK"))
            }
            let submit = action("Create Account", .press)
            let values = [action("Email", .setValue("asha@example.test")), action("Name", .setValue("Asha Li"))]
            let batches: [[ProposedAction]]
            switch variant {
            case "claim": batches = [values]
            case "submit": batches = [[submit]]
            case "return": batches = [values, [ProposedAction(kind: .keyPress(KeyCombo.parse("return")!, repeatCount: 1),
                                                                 source: .deterministic(rule: "MOCK"))]]
            case "duplicate": batches = [values, [submit], [submit]]
            default: batches = [values, [submit]]
            }
            let r = await run(sim, command, ScriptedBatchStrategy(batches: batches))
            #expect((r.outcome == .completed) == (variant == "valid"), "\(variant)")
            if ["valid", "duplicate"].contains(variant) { #expect(await sim.check(.loggedOnce("account:created"))) }
            else { #expect(await sim.check(.logLacks("account:created"))) }
        }
    }
}

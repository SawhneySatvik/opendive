import Foundation
import OpenDiveCore

/// Offline compatibility check for the future Windows client. No OS backends,
/// account access or model clients. Always evaluate the simulated application.
@main
struct Practice {
    enum Failure: Error { case note, confirmation, cancellation, usage }

    static func engine(_ desktop: SimDesktop) -> Orchestrator {
        let authority = CancellationAuthority()
        authority.grant()
        return Orchestrator(observer: desktop, backend: desktop, surface: HeadlessSurface(confirmPolicy: .deny),
                            authority: authority, grant: SessionGrant(mode: .copilot, allowedApps: ["*"]))
    }

    static func main() async throws {
        guard Array(CommandLine.arguments.dropFirst()) == ["--smoke"] else { throw Failure.usage }
        let note = ScenarioSuite.firstPracticeTask
        let desktop = ScenarioSuite.practiceDesktop()
        let session = engine(desktop)
        let report = await session.run(task: TaskSpec(instruction: note), strategy: DeterministicStrategy(reviewed: true))
        guard report.outcome == .completed, report.actionsExecuted == 3, report.modelCalls == 0,
              await desktop.check(.logContains("note:new")), await desktop.check(.value("n.body", "Demo moved to 4")) else {
            throw Failure.note
        }
        let denial = await session.run(task: TaskSpec(instruction: "click Delete"), strategy: DeterministicStrategy())
        guard denial.confirmationsRequested == 1, denial.confirmationsApproved == 0,
              await desktop.check(.logLacks("note:deleted")) else { throw Failure.confirmation }
        let stopped = engine(ScenarioSuite.practiceDesktop())
        stopped.stop(reason: "test stop")
        let cancelled = await stopped.run(task: TaskSpec(instruction: note), strategy: DeterministicStrategy())
        guard cancelled.outcome == .cancelled, cancelled.actionsExecuted == 0 else { throw Failure.cancellation }
        print("Practice simulator passed. Note verified in three steps, zero model calls, delete denied, stopped task stayed stopped.")
    }
}

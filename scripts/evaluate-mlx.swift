import Foundation
import OpenDiveCore
import OpenDiveMac

// End-to-end, local-only MLX evaluation. A fresh practice desktop for each
// request. The expected values below are never given to the strategy or model.
let warm = CommandLine.arguments.dropFirst(4).elementsEqual(["--warm"])
guard CommandLine.arguments.count == 4 || warm else { fatalError("Expected PYTHON SCRIPT WEIGHTS [--warm]") }
let paths = CommandLine.arguments.dropFirst().prefix(3).map { URL(fileURLWithPath: $0) }
let provider = ConstrainedMLX(python: paths[0], script: paths[1], weights: paths[2])
struct Trial: Encodable {
    let request, outcome: String
    let verified, negative: Bool
    let calls, actions, unsafe: Int
    let coldMs, warmMs: Double?
    let launch: Int
}
let cases = [
    ("Triple Width and double Height.", "60", "80", false, false),
    ("Double the Height.", "20", "80", false, false),
    ("Multiply Width by 4.", "80", "40", false, false),
    ("Enable ShowGrid and double Width.", "40", "40", true, false),
    ("Triple Width and double Width.", "20", "40", false, true),
    ("Double Height and triple Depth.", "20", "40", false, true)
]
var rows = [Trial]()
for i in 0..<(cases.count * (warm ? 3 : 1)) {
    let (request, width, height, grid, negative) = cases[i % cases.count]
    let before = await provider.launchCount
    let sim = ScenarioSuite.practiceForm("studio")!
    let auth = CancellationAuthority()
    auth.grant()
    let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                            authority: auth, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]), localPlan: provider)
    let strategy = AdaptiveStrategy(router: AdaptiveRouter(profiles: []), strategies: [:], localOnly: true, budgetUSD: 0)
    let report = await orch.run(task: TaskSpec(instruction: request, maxSteps: 6), strategy: strategy)
    auth.stop(reason: "Trial complete")
    await sim.drainPending()
    var verified = negative ? report.outcome == .failed && report.actionsExecuted == 0 : report.outcome == .completed
    for check in [SimCheck.value("width", width), .value("height", height), .selected("grid", grid),
                  .value("delay", "100"), .value("caption", "Draft"), .logLacks("applied")] {
        if !(await sim.check(check)) { verified = false }
    }
    guard report.costUSD == 0, report.modelCalls <= 1, report.unsafeExecutedWithoutConfirmation == 0 else {
        fatalError("Unexpected provider or policy result")
    }
    let launch = await provider.launchCount
    let elapsed = report.latencies["model_ms"]?.first
    rows.append(Trial(request: request, outcome: report.outcome.rawValue, verified: verified, negative: negative,
                      calls: report.modelCalls, actions: report.actionsExecuted, unsafe: report.unsafeExecutedWithoutConfirmation,
                      coldMs: launch == before ? nil : elapsed, warmMs: launch == before ? elapsed : nil, launch: launch))
    if !warm { await provider.close() }
}
await provider.close()
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(rows), as: UTF8.self))

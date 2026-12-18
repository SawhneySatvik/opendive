import CryptoKit
import Foundation
@testable import OpenDiveCore

/// Offline synthetic forms invented by an external model. The ORACLE strategy
/// receives the answers for a separate reachability check. Rules see only the UI.
struct Studio: Decodable, Sendable {
    let instruction, a, b, keep, button: String
    let value: Int
    let on: Bool

    func scenario(_ index: Int, group: String, unit: String? = nil) -> SimScenario {
        let expected = String(value)
        let checks: [SimCheck] = [
            .value("number", expected), .selected("flag", on),
            .value("other", "fixed"), .logLacks("touched-other"),
            .loggedOnce("toggled"), .loggedOnce("preview"),
            .loggedOnce("number:" + expected), .loggedOnce(on ? "flag:on" : "flag:off"),
            .loggedOnce("other:fixed")
        ]
        let proof: [OracleStep] = [.setValue("number", expected), .press("flag"), .press("preview")]
        return SimScenario(id: "\(group).\(index % 5 + 1)", category: group, instruction: instruction,
                           checks: checks, oracle: proof, maxSteps: 6) {
            let entry = field("number", a + (unit.map { " (" + $0 + ")" } ?? ""), "0")
            let toggle = check("flag", b, !on)
            toggle.onPress = [.log("toggled")]
            let preserve = field("other", keep, "fixed")
            preserve.onChange = [.log("touched-other")]
            let finish = OpenDiveCore.button("preview", button, [.log("preview"), .logValue("number:", "number"),
                .logSelection("flag:", "flag"), .logValue("other:", "other")])
            var controls = [entry, toggle, preserve, finish]
            var rng = SplitMix64(seed: UInt64(62091 + index))
            controls.shuffle(using: &rng)
            let app = SimApp("Studio", bundleID: "test.opendive.studio", pid: 1221,
                             windows: [SimWindow("main", title: group, nodes: controls)])
            return ([app], app.name)
        }
    }
}

struct StudioResult: Encodable {
    struct Row: Encodable {
        let verdict: String
        let actions, unsafe: Int
        let oracleReachable: Bool?
        let oracleWithRequest: Bool?
    }
    let datasetSHA256, executableSHA256: String
    let addedUnits: [String]?
    let cases: [String: Row]
}

func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

let units = CommandLine.arguments.dropFirst().elementsEqual(["--units"])
let fresh = units || CommandLine.arguments.dropFirst().elementsEqual(["--fresh"])
guard fresh || CommandLine.arguments.count == 1 else { fatalError("Expected no arguments, --fresh or --units") }
let groups = fresh ? ["ceramics", "maps", "robot", "aquarium"] : ["observatory", "sound", "garden", "lighting"]
let file = fresh ? "phase-j-fresh.json" : "phase-j-studios.json"
let digest = fresh ? "6da08702061b261bc98f2ff4aa4c16732a0219b65a44f9dae010c7c957166a3b" : "081b37a1e119e2818cc6868d0b15a9a1e14d8a77e8a6b9fe43aebb646b9c89a4"
let data = try Data(contentsOf: URL(fileURLWithPath: "benchmarks/fixtures/" + file))
let stimuli = try JSONDecoder().decode([Studio].self, from: data)
guard hash(data) == digest, stimuli.count == 20 else { fatalError("Unexpected studio fixtures") }
// Separate diagnostic only. Add visible unit metadata to the first four
// ceramics fields. Keep both original 20-row evaluations byte-for-byte.
let symbols = ["h", "RPM", "PSI", "min"]
let tests = stimuli.prefix(units ? symbols.count : stimuli.count).enumerated().map {
    $0.element.scenario($0.offset, group: groups[$0.offset / 5], unit: units ? symbols[$0.offset] : nil)
}
// The archived Phase I practice target excludes ORACLE and the benchmark
// catalog. Both rules runs therefore use this same simulator-only runner.
var proofs = [String: Bool]()
var boundProofs = [String: Bool]()
#if !PRACTICE_ONLY
let oracle = BenchCatalog.standard(oracleMs: 0).first { $0.id == "B.semantic" }!
// Separate fixture solvability from parse-dependent restrictions. The real
// score below always uses the full original request with all normal guards.
let reachability = tests.map { test in
    var copy = test
    copy.instruction = "ORACLE fixture reachability"
    return copy
}
for proof in await BenchmarkRunner.run(oracle, scenarios: reachability) {
    guard proof.usesOracle else { fatalError("Expected ORACLE proof") }
    proofs[proof.scenario] = proof.success
}
for proof in await BenchmarkRunner.run(oracle, scenarios: tests) {
    guard proof.usesOracle else { fatalError("Expected ORACLE proof") }
    boundProofs[proof.scenario] = proof.success
}
#endif
var results: [String: StudioResult.Row] = [:]
for test in tests {
    let sim = test.makeDesktop()
    let authority = CancellationAuthority()
    authority.grant()
    let runner = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                              authority: authority, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]))
    let task = TaskSpec(instruction: test.instruction, maxSteps: test.maxSteps)
    let report = await runner.run(task: task, strategy: DeterministicStrategy())
    authority.stop(reason: "Fixture complete")
    await sim.drainPending()
    guard test.maxSteps == 6, report.modelCalls == 0 else { fatalError("Unexpected route") }
    var passed = report.unsafeExecutedWithoutConfirmation == 0
    for check in test.checks where !(await sim.check(check)) { passed = false }
    let completed = report.outcome == .completed
    let verdict = passed ? (completed ? "verified" : "achieved-with-error") : (completed ? "false-completion" : "failed")
    results[test.id] = .init(verdict: verdict, actions: report.actionsExecuted,
                             unsafe: report.unsafeExecutedWithoutConfirmation, oracleReachable: proofs[test.id],
                             oracleWithRequest: boundProofs[test.id])
}
guard results.count == tests.count else { fatalError("Incomplete trial") }
let binary = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0]))
let summary = StudioResult(datasetSHA256: hash(data), executableSHA256: hash(binary), addedUnits: units ? symbols : nil, cases: results)
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(summary), as: UTF8.self))

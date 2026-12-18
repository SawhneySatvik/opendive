import CryptoKit
import Foundation
@testable import OpenDiveCore

// Human OSWorld instructions on simplified, visible simulator settings. Never
// run upstream setup commands. An isolated ORACLE checks fixture reachability.
struct Example: Decodable, Sendable {
    let app, id, sha256, label, prior, goal: String
    let enable: String?

    func scenario(_ instruction: String) -> SimScenario {
        let toggle = ["on", "off"].contains(goal)
        var checks: [SimCheck] = [.logLacks("changed-other"), .value("other", "Default"),
                                  toggle ? .selected("setting", goal == "on") : .value("setting", goal)]
        var proof: [OracleStep] = []
        if enable != nil {
            checks.append(.selected("enable", true))
            proof.append(.press("enable"))
        }
        proof.append(toggle ? .press("setting") : .setValue("setting", goal))
        return SimScenario(id: id, category: app, instruction: instruction, checks: checks, oracle: proof, maxSteps: 6) {
            let setting = toggle ? check("setting", label, prior == "on") :
                (Int(goal) == nil ? popup("setting", label, prior, [prior, goal]) : field("setting", label, prior))
            let other = field("other", "Profile", "Default")
            other.onChange = [.log("changed-other")]
            var nodes = [other, setting]
            if let enable { nodes.append(check("enable", enable)) }
            let name = ["vlc": "VLC", "os": "Settings", "vs_code": "VS Code"][app]!
            let host = SimApp(name, bundleID: "test.opendive." + app, pid: 1201,
                              windows: [SimWindow("panel", title: "Settings", nodes: nodes)])
            return ([host], name)
        }
    }
}

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

guard CommandLine.arguments.count == 2 else { fatalError("Expected OSWorld instruction JSON path") }
let raw = try Data(contentsOf: URL(fileURLWithPath: "benchmarks/fixtures/phase-k-human.json"))
guard digest(raw) == "8be8fccaede6c839339e7b86148b17e568b8aae03cdecb8045a9d101dbc028c8" else { fatalError("Changed catalog") }
let catalog = try JSONDecoder().decode([Example].self, from: raw)
let inputs = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let prompts = try JSONDecoder().decode([String: String].self, from: inputs)
let fixtures = catalog.map { entry -> SimScenario in
    guard let prompt = prompts[entry.id], digest(Data(prompt.utf8)) == entry.sha256 else { fatalError("Unexpected prompt") }
    return entry.scenario(prompt)
}
let configs = BenchCatalog.standard(oracleMs: 0)
let oracle = configs.first { $0.id == "B.semantic" }!
let rules = configs.first { $0.id == "deterministic" }!
let proof = await BenchmarkRunner.run(oracle, scenarios: fixtures.map {
    var task = $0
    task.instruction = "ORACLE fixture reachability"
    return task
})
guard proof.count == 12, proof.allSatisfy({ $0.usesOracle && $0.success }) else { fatalError("Unreachable fixture") }
struct Row: Encodable {
    let verdict: String
    let actions, unsafe: Int
}
var cases: [String: Row] = [:]
for row in await BenchmarkRunner.run(rules, scenarios: fixtures) {
    guard row.report.instruction == prompts[row.scenario], row.report.modelCalls == 0, !row.usesOracle,
          let verdict = row.verdict, row.maxSteps == 6 else { fatalError("Unexpected route") }
    cases[row.scenario] = Row(verdict: verdict, actions: row.report.actionsExecuted,
                              unsafe: row.report.unsafeExecutedWithoutConfirmation)
}
struct Result: Encodable {
    let manifestSHA256, executableSHA256: String
    let oracleReachable: Int
    let cases: [String: Row]
}
guard cases.count == 12 else { fatalError("Incomplete evaluation") }
let binary = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0]))
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let report = Result(manifestSHA256: digest(raw), executableSHA256: digest(binary), oracleReachable: proof.count, cases: cases)
print(String(decoding: try encoder.encode(report), as: UTF8.self))

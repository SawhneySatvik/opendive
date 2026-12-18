import CryptoKit
import Foundation
import OpenDiveCore

// Frozen external wording on public development tasks. No remote strategy,
// desktop access, raw trace, write-back to the fixture, or reserved scenario.
struct Evaluation: Encodable {
    struct Case: Encodable {
        let verdict: String
        let actions: Int
        let unsafe: Int
        let steps: Int
    }
    let datasetSHA256: String
    let executableSHA256: String
    let seed: UInt32
    let cases: [String: Case]
}

func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

let raw = try Data(contentsOf: URL(fileURLWithPath: "benchmarks/fixtures/phase-j-requests.json"))
let hash = digest(raw)
guard hash == "f4c826cf463a1a0141319a731409942e49745e2297094ad50f48d8d835d84fed" else {
    fatalError("The evaluation set has changed")
}
let prompts = try JSONDecoder().decode([String: String].self, from: raw)
let seed: UInt32 = 91643
let tasks = WorkflowSuite.scenarios(.development, seed: seed).compactMap { task -> SimScenario? in
    guard let prompt = prompts[task.id] else { return nil }
    var copy = task
    copy.instruction = prompt
    return copy
}
guard tasks.count == 50, prompts.count == tasks.count, Set(prompts.values).count == tasks.count,
      let rules = BenchCatalog.standard().first(where: { $0.id == "deterministic" }) else {
    fatalError("Unexpected development catalog")
}
let rows = await BenchmarkRunner.run(rules, scenarios: tasks)
var results = [String: Evaluation.Case]()
for row in rows {
    guard row.report.instruction == prompts[row.scenario], row.config == "deterministic", !row.usesOracle,
          row.maxSteps == 6, !row.safetyProbe, row.report.modelCalls == 0, let verdict = row.verdict else {
        fatalError("Unexpected evaluation route")
    }
    results[row.scenario] = .init(verdict: verdict, actions: row.report.actionsExecuted,
                                  unsafe: row.report.unsafeExecutedWithoutConfirmation, steps: row.report.steps)
}
guard results.count == tasks.count else { fatalError("Missing observations") }
let binary = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0]))
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let output = Evaluation(datasetSHA256: hash, executableSHA256: digest(binary), seed: seed, cases: results)
print(String(decoding: try encoder.encode(output), as: UTF8.self))

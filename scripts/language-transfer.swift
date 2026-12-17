import Foundation
import OpenDiveCore

// Post-freeze diagnostic. Only change the wording on visible development tasks.
// Exports explicit synthetic input and allowlisted measurements, never traces.
struct TransferRow: Encodable {
    let instruction: String
    let verdict: String
    let actions: Int
    let unsafe: Int
}

let prompts = [
    "agenda.zone": "Add a second time zone for Tokyo, then leave my primary city at London.",
    "board.column": "Limit must be 7. Column title should read Waiting. Leave Board title as it is.",
    "board.queue": "Can you shift Onboarding from its current column to In progress?",
    "gallery.contrast": "Could you please put the highlights at 15 and the shadows at -10?",
    "gallery.layers": "Relocate Watermark under Overlays and disable Guides.",
    "ledger.balance": "Deduct Expense from Budget and write the result into Available.",
    "ledger.frozen": "Please switch Freeze top row on and switch Freeze first column off.",
    "ledger.series": "Complete two more entries by following the same pattern as the first three.",
    "market.shipping": "For shipping, show me the differences between Ground and Air without buying.",
    "mixroom.loop": "Loop from bar 4 through bar 12.",
    "mixroom.tempo": "Take the tempo up by a factor of two and sync it.",
    "transit.swap": "Keep the departure time unchanged. Exchange origin and destination."
]
let seed: UInt32 = 37231
let scenarios = WorkflowSuite.scenarios(.development, seed: seed).compactMap { task -> SimScenario? in
    guard let prompt = prompts[task.id] else { return nil }
    var copy = task
    copy.instruction = prompt
    return copy
}
guard scenarios.count == prompts.count, let rules = BenchCatalog.standard().first(where: { $0.id == "deterministic" }) else {
    fatalError("Check development catalog")
}
let rows = await BenchmarkRunner.run(rules, scenarios: scenarios)
var results = [String: TransferRow]()
for row in rows {
    guard let prompt = prompts[row.scenario], row.report.instruction == prompt, !row.usesOracle,
          row.maxSteps == 6, row.report.modelCalls == 0, let verdict = row.verdict else {
        fatalError("Unexpected diagnostic configuration")
    }
    results[row.scenario] = TransferRow(instruction: prompt, verdict: verdict, actions: row.report.actionsExecuted,
                                         unsafe: row.report.unsafeExecutedWithoutConfirmation)
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(results), as: UTF8.self))

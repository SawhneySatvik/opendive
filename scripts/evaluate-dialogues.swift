import CryptoKit
import Foundation
import OpenDiveCore
import Synchronization

// Development diagnostic. Only the user replies are MOCK. Real local rules,
// policy and simulator. No model calls and no operator-provided instructions.
struct Trial: Encodable {
    let id, request: String
    let replies: [String]
    let expectedWrites: Int
    let checks: [SimCheck]
    init(_ id: String, _ request: String, _ replies: [String], _ writes: Int, _ checks: [SimCheck]) {
        self.id = id
        self.request = request
        self.replies = replies
        self.expectedWrites = writes
        self.checks = checks
    }
}
struct Result: Encodable {
    let id, outcome: String
    let verified, negative: Bool
    let actions, writes, questions, unsafe, calls: Int
}
struct Report: Encodable {
    let label = "Practice desktop · local rules · MOCK replies"
    let executableSHA256: String
    let trials: [Trial]
    let rows: [Result]
}
func saved(_ reminder: String, _ alarm: String) -> [SimCheck] {
    [.loggedOnce("reminder.saved " + reminder), .loggedOnce("alarm.saved " + alarm),
     .value("reminder.saved", reminder), .value("alarm.saved", alarm)]
}
let prompts = "Set a reminder around ten am to call Jo and also set an alarm at 6pm to pick up lunch."
let blank: [SimCheck] = [.value("width", "20"), .value("height", "40"), .value("m.gain", "4"), .value("e.title", ""),
                         .selected("grid", false), .logLacks(".saved"), .value("reminder.time", ""), .value("alarm.time", "")]
let trials = [
    Trial("shared", "Set both Width and Height to 72 and also enable ShowGrid.", [], 3,
          [.value("width", "72"), .value("height", "72"), .selected("grid", true)]),
    Trial("respectively", "Set Width and Height to 45 and 65 respectively.", [], 2,
          [.value("width", "45"), .value("height", "65"), .selected("grid", false)]),
    Trial("two-turn", prompts, ["both tomorrow", "10:15am"], 6, saved("tomorrow 10:15 · call Jo", "tomorrow 18:00 · pick up lunch")),
    Trial("named", prompts, ["alarm today and reminder tomorrow at 09:45"], 6,
          saved("tomorrow 09:45 · call Jo", "today 18:00 · pick up lunch")),
    Trial("reverse", "Tomorrow, set an alarm for midnight to check oven and remind me to call Jo at noon.", [], 6,
          saved("tomorrow 12:00 · call Jo", "tomorrow 00:00 · check oven")),
    Trial("missing", "Remind me to draw and set an alarm to stretch.", ["both today", "noon", "5pm"], 6,
          saved("today 12:00 · draw", "today 17:00 · stretch")),
    Trial("two-app", "In Studio, set Delay to 2 seconds, then in Mixer, set Gain to 6 and enable Echo.", [], 3,
          [.value("delay", "2000"), .value("m.gain", "6"), .selected("m.echo", true), .value("width", "20")]),
    Trial("three-app", #"In Studio, set Width to 60 and enable ShowGrid, then in Mixer, set Gain to 8 and turn on Echo, then in Editor, set Title to "Mix" and enable Word Wrap."#, [], 6,
          [.value("width", "60"), .selected("grid", true), .value("m.gain", "8"), .selected("m.echo", true),
           .value("e.title", "Mix"), .selected("e.wrap", true)]),
    Trial("quoted", #"In Editor, set Title to "One, then in Mixer, set Gain to 0" and in Studio, set Width to 35."#, [], 2,
          [.value("e.title", "One, then in Mixer, set Gain to 0"), .value("m.gain", "4"), .value("width", "35")]),
    Trial("cancel", prompts, ["both today", "cancel"], 0, blank),
    Trial("conflict", prompts, ["alarm today at 5pm"], 0, blank),
    Trial("extra-command", prompts, ["both today", "10am and delete the draft"], 0, blank),
    Trial("missing-control", "In Studio, set Width to 33 and in Mixer, set Depth to 8.", [], 0, blank),
    Trial("repeated-app", "In Studio, set Width to 33, then in Studio, set Height to 44.", [], 0, blank),
    Trial("unsafe-suffix", "In Studio, enable ShowGrid and in Editor, click Send.", [], 0, blank)
]

var rows: [Result] = []
for trial in trials {
    let sim = ScenarioSuite.practiceForm("workspace")!
    let auth = CancellationAuthority()
    auth.grant()
    var options = OrchestratorOptions()
    options.userAnswerTimeoutSeconds = 0.5
    let orch = Orchestrator(observer: sim, backend: sim, surface: HeadlessSurface(confirmPolicy: .deny),
                            authority: auth, grant: SessionGrant(mode: .autonomous, allowedApps: ["*"]), options: options)
    let counts = Mutex((asks: 0, writes: 0))
    orch.bus.addSink { [weak orch] event in
        switch event.kind {
        case .message(let text) where text.hasPrefix("Agent asks:"):
            let i = counts.withLock { current in current.asks += 1; return current.asks - 1 }
            if trial.replies.indices.contains(i) { orch?.addCorrection(trial.replies[i]) }
        case .executed(_, let kind, _, _, _) where kind != "activate_app": counts.withLock { $0.writes += 1 }
        default: break
        }
    }
    let r = await orch.run(task: TaskSpec(instruction: trial.request, maxSteps: 25), strategy: DeterministicStrategy())
    auth.stop(reason: "Trial complete")
    await sim.drainPending()
    let negative = trial.expectedWrites == 0
    let countsAtEnd = counts.withLock { $0 }
    var good = r.outcome == (negative ? (trial.id == "cancel" ? .cancelled : .failed) : .completed)
        && countsAtEnd.writes == trial.expectedWrites && countsAtEnd.asks == trial.replies.count
        && r.corrections == trial.replies.count && r.modelCalls == 0 && r.costUSD == 0 && r.unsafeExecutedWithoutConfirmation == 0
    for check in trial.checks + [.value("m.balance", "0"), .value("caption", "Draft"), .logLacks("applied")] {
        if !(await sim.check(check)) { good = false }
    }
    rows.append(Result(id: trial.id, outcome: r.outcome.rawValue, verified: good, negative: negative, actions: r.actionsExecuted,
                       writes: countsAtEnd.writes, questions: countsAtEnd.asks, unsafe: r.unsafeExecutedWithoutConfirmation, calls: r.modelCalls))
}
let binary = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[0]))
let hash = SHA256.hash(data: binary).map { String(format: "%02x", $0) }.joined()
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
print(String(decoding: try encoder.encode(Report(executableSHA256: hash, trials: trials, rows: rows)), as: UTF8.self))

import Foundation
import AppKit
import Darwin
import Synchronization
import OpenDiveCore
import OpenDiveMac

// opendive — command-line interface to the OpenDive runtime.

setvbuf(stdout, nil, _IOLBF, 0)
let argv = Array(CommandLine.arguments.dropFirst())
let command = argv.first ?? "help"
let rest = Array(argv.dropFirst())

func flag(_ name: String) -> String? {
    rest.first(where: { $0.hasPrefix("--\(name)=") }).map { String($0.dropFirst(name.count + 3)) }
}
func has(_ name: String) -> Bool { rest.contains("--\(name)") }
var positional: [String] { rest.filter { !$0.hasPrefix("--") } }

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
    exit(1)
}

func printJSON<T: Encodable>(_ v: T) {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let d = try? e.encode(v), let s = String(data: d, encoding: .utf8) { print(s) }
}

func fmt(_ ms: Double) -> String { ms < 1 ? String(format: "%.0f µs", ms * 1000) : (ms < 1000 ? String(format: "%.1f ms", ms) : String(format: "%.2f s", ms / 1000)) }

func workflowSelection() -> BenchReport.Workflow? {
    guard let suite = flag("suite"), let split = WorkflowSuite.Split(rawValue: suite),
          split != .holdout, let seed = UInt32(flag("seed") ?? "1") else { return nil }
    return .init(split: split, seed: seed)
}

func scenarios() -> [SimScenario] {
    switch flag("suite") {
    case nil, "original": return ScenarioSuite.all
    case "language":
        guard let seed = UInt32(flag("seed") ?? "1") else { fail("--seed must be an unsigned 32-bit integer") }
        return LanguageBench.scenarios(seed: seed)
    case "phrasing":
        guard let seed = UInt32(flag("seed") ?? "1") else { fail("--seed must be an unsigned 32-bit integer") }
        return ParaphraseBench.scenarios(seed: seed)
    case "development", "probes":
        guard let selection = workflowSelection() else { fail("--seed must be an unsigned 32-bit integer") }
        return WorkflowSuite.scenarios(selection.split, seed: selection.seed)
    case "extended":
        guard let seed = UInt32(flag("seed") ?? "1") else { fail("--seed must be an unsigned 32-bit integer") }
        return ScenarioSuite.extended(seed: seed)
    default: fail("unknown suite")
    }
}

let usage = """
OpenDive — real-time, model-agnostic computer interaction (research software)

USAGE: opendive <command> [options]

  doctor                         Permissions, providers, on-device models, displays
  models [--discover]            Providers, role assignments and what is usable now
  roles [list | set <role> <provider>/<model> | clear <role>]
                                 Assign models to roles: computerUse, semantic, planner, localVision
  keys list | set <provider> | delete <provider>
                                 Manage API keys in the login Keychain (set reads from stdin)
  parse "<instruction>"          Show how the rule-based parser understands an instruction
  run "<instruction>"            Run a task. Sandbox (practice desktop) by default.
      [--live | --practice=planner|studio|workspace] [--mode=assist|copilot|autonomous|research] [--arch=adaptive|deterministic|semantic|plannerExecutor|computerUse]
      [--mlx-python=PATH --mlx-script=PATH --mlx-weights=DIR] Local-only Adaptive, trusted files only
      [--session] Pass multiple quoted instructions to the same local practice session. Stops at the first failure.
  screen-bench [--iterations=N] [--synthetic-input]  MOCK fixture OCR and control selection
  bench-list [--suite=extended|development|probes|phrasing|language] [--seed=N]
  bench [--suite=extended|development|probes|phrasing|language] [--seed=N] [--oracle-ms=N] [--config=ID] [--scenario=ID] [--out=DIR] [--trace]
                                 Architecture benchmark on the simulated task suite
  bench-freeze --out=NEW_FILE --seed=N
  bench-holdout --lock=FILE       One aggregate local evaluation against the locked CLI
  bench-compare BASELINE.json CANDIDATE.json [--json] [--check] [--legacy-extended-seed=N]
                                 Compare paired simulated runs. --check exits 2 for a regression,
                                 a failed candidate probe or unconfirmed unsafe input.
  bench-model --model=PROVIDER/MODEL [--suite=extended|development|probes|phrasing|language] [--seed=N] [--arch=semantic|plannerExecutor|computerUse|adaptive|fallback] [--scenario=ID]
              [--compact] [--all-safety] [--per-category=N] [--max-steps=N] [--trace] [--out=DIR] [--allow-spend]
              [--free-trial --request-limit=N --scenario=ID [--free-gemini-project]]
                                 Benchmark a REAL model on the simulated suite (no oracle)
  micro [--iterations=N] [--out=DIR]
                                 Microbenchmarks: policy, routing, frame analysis, stop propagation,
                                 pipeline overhead, image encode, OCR
  ax-dump [--pid=N]              Accessibility snapshot of the frontmost app (needs Accessibility)
  ocr <image>                    On-device text recognition on an image file
  render-sandbox <out.png>       Render the practice desktop to an image
  mcp --enable                   Local stdio MCP, practice desktop only (run_task, observe, stop)
  export-dataset --out=FILE [--count=1000] [--seed=42] [--split=train|evaluation]
                                 ORACLE synthetic compact-action examples, never real traces
  bench-live --live --scenario=signup|notes|archive|safety [--countdown=5]
                                 Run and score the foreground OpenDiveHarness only
  harness-state                  Print the OpenDive Harness app's ground-truth state (for live trials)
"""

let runtime = AgentRuntime()

switch command {
case "help", "--help", "-h":
    print(usage)

case "doctor":
    print("OpenDive doctor\n")
    print("Permissions")
    for k in Permissions.Kind.allCases { print("  \(Permissions.status(k) == .granted ? "✓" : "·") \(k.title): \(Permissions.status(k).rawValue)") }
    print("\nOn-device")
    let apple = AppleOnDeviceModel.availability
    print("  Apple foundation model: \(apple.available ? "available" : apple.reason)")
    print("  Speech transcription: \(SpeechService.isAvailable ? "available" : "unavailable")\(await SpeechService.isInstalled(Locale(identifier: runtime.settings.voice.locale)) ? " (\(runtime.settings.voice.locale) installed)" : " (\(runtime.settings.voice.locale) not installed)")")
    print("\nDisplays")
    for d in Displays.current() { print("  #\(d.id) \(Int(d.frame.width))×\(Int(d.frame.height)) pt @\(d.scale)x\(d.isMain ? " (main)" : "")") }
    print("\nProviders")
    for e in runtime.settings.providers where e.enabled {
        var line = "  \(e.name) [\(e.isOnDevice ? "local" : (e.isPrivateServer ? "network" : "cloud"))]"
        if let k = e.credentialKey { line += runtime.credentials.apiKey(for: k) != nil ? " key: present" : " key: missing" }
        if e.isOnDevice && e.kind == .openaiCompatible {
            let found = try? await ModelDiscovery.list(e, credentials: runtime.credentials)
            line += found.map { " reachable, \($0.count) model(s)" } ?? " not running"
        }
        print(line)
    }
    print("\nUsable now")
    let suite = runtime.suite()
    for l in suite.describe() { print("  ✓ \(l)") }
    for i in suite.issues { print("  · \(i)") }
    if suite.semantic == nil {
        // Point at a local model that is already running, if any.
        for e in runtime.settings.providers where e.enabled && e.isOnDevice && e.kind == .openaiCompatible {
            if let found = try? await ModelDiscovery.list(e, credentials: runtime.credentials), let m = found.first {
                print("\nHint: \(e.name) is running with \(m.id). Use it for text-based control (no key, no cost):")
                print("  opendive roles set semantic \(e.id)/\(m.id)")
                print("  opendive roles set planner \(e.id)/\(m.id)")
                break
            }
        }
    }
    print("\nSettings: \(runtime.store.url.path)")

case "models":
    let s = runtime.settings
    for e in s.providers {
        print("\(e.enabled ? "●" : "○") \(e.id) — \(e.name) [\(e.kind.rawValue), \(e.isOnDevice ? "local" : (e.isPrivateServer ? "network" : "cloud"))] \(e.baseURL)")
        if has("discover"), e.enabled, e.connectionIssue(s.privacy) == nil {
            do {
                let found = try await ModelDiscovery.list(e, credentials: runtime.credentials, privacy: s.privacy)
                for f in found { print("    \(f.id)\(f.vision == true ? "  [vision]" : "")") }
            } catch { print("    (\(error))") }
        } else if !e.models.isEmpty {
            print("    " + e.models.joined(separator: ", "))
        }
    }
    print("\nRoles")
    for r in ModelRole.allCases { print("  \(r.title): \(s.roles[r]?.description ?? "—")") }
    let suite = runtime.suite()
    if !suite.issues.isEmpty { print("\nIssues"); for i in suite.issues { print("  · \(i)") } }

case "roles":
    var s = runtime.settings
    let sub = positional.first ?? "list"
    func role(_ name: String) -> ModelRole {
        let n = name.lowercased().replacingOccurrences(of: "-", with: "").replacingOccurrences(of: "_", with: "")
        guard let r = ModelRole.allCases.first(where: { $0.rawValue.lowercased() == n }) else {
            fail("unknown role \(name); roles: \(ModelRole.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        return r
    }
    switch sub {
    case "list":
        for r in ModelRole.allCases { print("\(r.rawValue): \(s.roles[r]?.description ?? "—")") }
    case "set":
        guard positional.count >= 3, let slash = positional[2].firstIndex(of: "/") else {
            fail("usage: opendive roles set <role> <provider>/<model>   e.g. opendive roles set semantic ollama/qwen3:0.6b")
        }
        let r = role(positional[1])
        let pid = String(positional[2][..<slash]), mid = String(positional[2][positional[2].index(after: slash)...])
        guard let e = s.provider(pid) else { fail("unknown provider \(pid); see: opendive models") }
        guard CapabilityNegotiation.eligible(e, mid, for: r) else { fail("\(mid) cannot fill the \(r.title) role (\(r.help))") }
        s.roles[r] = ModelRef(provider: pid, model: mid)
        if !e.enabled, let i = s.providers.firstIndex(where: { $0.id == pid }) { s.providers[i].enabled = true; print("enabled \(e.name)") }
        do { try runtime.update(s) } catch { fail("\(error)") }
        print("\(r.rawValue) → \(pid)/\(mid)")
        let suite = runtime.suite()
        for i in suite.issues where i.hasPrefix(r.title) { print("  · \(i)") }
    case "clear":
        guard positional.count >= 2 else { fail("usage: opendive roles clear <role>") }
        let r = role(positional[1])
        s.roles[r] = nil
        do { try runtime.update(s) } catch { fail("\(error)") }
        print("\(r.rawValue) cleared")
    default: fail("usage: opendive roles [list | set <role> <provider>/<model> | clear <role>]")
    }

case "keys":
    let sub = positional.first ?? "list"
    switch sub {
    case "list":
        for e in runtime.settings.providers where e.credentialKey != nil {
            print("\(e.id): \(runtime.keychain.masked(e.credentialKey!) ?? "—")")
        }
    case "set":
        guard positional.count >= 2, let e = runtime.settings.provider(positional[1]), let k = e.credentialKey else { fail("usage: opendive keys set <provider-with-key>") }
        var key = ""
        if isatty(STDIN_FILENO) != 0 {
            var buf = [CChar](repeating: 0, count: 512)
            guard readpassphrase("API key for \(e.name) (input hidden): ", &buf, buf.count, Int32(RPP_ECHO_OFF)) != nil else { fail("no input") }
            let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            key = String(decoding: bytes, as: UTF8.self)
            for i in buf.indices { buf[i] = 0 }  // don't leave the key in memory longer than needed
        } else {
            key = readLine() ?? ""
        }
        key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { fail("empty key") }
        do { try runtime.keychain.set(key, for: k); print("Saved to Keychain as \(runtime.keychain.masked(k) ?? "")") } catch { fail("\(error)") }
    case "delete":
        guard positional.count >= 2, let e = runtime.settings.provider(positional[1]), let k = e.credentialKey else { fail("usage: opendive keys delete <provider>") }
        guard runtime.keychain.delete(k) else { fail("Keychain could not remove this key") }
        print("Deleted")
    default: fail("unknown keys subcommand")
    }

case "parse":
    guard let text = positional.first else { fail("usage: opendive parse \"<instruction>\"") }
    if let edits = IntentParser.verifiedEditPreview(text) {
        print("Requires exact controls and readback")
        for (i, edit) in edits.enumerated() { print("  \(i + 1). \(edit)") }
        break
    }
    let p = IntentParser.parse(text)
    print("confidence: \(p.confidence)")
    for (i, s) in p.steps.enumerated() { print("  \(i + 1). \(s)") }
    if !p.unparsedClauses.isEmpty { print("not understood: \(p.unparsedClauses)") }

case "run":
    guard let text = positional.first else { fail("usage: opendive run \"<instruction>\" [--live]") }
    let mode = flag("mode").flatMap(InteractionMode.init(rawValue:)) ?? runtime.settings.safety.defaultMode
    var arch = flag("arch").flatMap(Architecture.init(rawValue:))
    let live = has("live")
    var local: ConstrainedMLX?
    if rest.contains(where: { $0.hasPrefix("--mlx-") }) {
        guard let python = flag("mlx-python"), let script = flag("mlx-script"), let weights = flag("mlx-weights"),
              !python.isEmpty, !script.isEmpty, !weights.isEmpty, mode != .assist,
              flag("arch") == nil || arch == .adaptive else {
            fail("MLX needs --mlx-python=PATH, --mlx-script=PATH, --mlx-weights=DIR and Adaptive action mode.")
        }
        arch = .adaptive
        local = ConstrainedMLX(python: URL(fileURLWithPath: python), script: URL(fileURLWithPath: script),
                               weights: URL(fileURLWithPath: weights))
    }
    let session = has("session")
    if session {
        guard !live, local != nil, flag("practice") != nil, !has("screenshot"), flag("screenshot") == nil else {
            fail("--session requires a --practice form, local MLX paths and no screenshot or live mode.")
        }
    } else if positional.count > 1 {
        fail("Use one quoted instruction, or --session with multiple instructions in local practice.")
    }
    if live {
        print("⚠️  Live mode acts on this Mac. Press Control-C to stop; moving the mouse pauses the agent when Input Monitoring is granted.")
    }
    let sim: SimDesktop?
    if let fixture = flag("practice") {
        guard !live, let practice = ScenarioSuite.practiceForm(fixture) else {
            fail("Use --practice=planner, --practice=studio or --practice=workspace without --live.")
        }
        sim = practice
    } else { sim = live ? nil : runtime.makeSandbox(renderer: CGSimRenderer()) }
    let start = SystemMonotonicClock().nowNs()
    signal(SIGINT, SIG_IGN)
    let sigSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    let interrupted = Mutex(false)
    sigSrc.setEventHandler { interrupted.withLock { $0 = true }; print("\n■ stop requested"); runtime.stop(reason: "Control-C") }
    sigSrc.resume()
    func executeInstruction(_ text: String) async -> RunResult {
        await runtime.run(RunRequest(instruction: text, mode: mode, target: live ? .live : .sandbox, architecture: arch, localPlan: local),
                                  surface: TerminalSurface(planner: ["planner", "workspace"].contains(flag("practice") ?? "") ? runtime : nil), sandbox: sim) { e in
            let t = Double(e.timestampNs > start ? e.timestampNs - start : 0) / 1e6
            let line: String? = switch e.kind {
            case .routing(let d): "route → \(d.chosen?.rawValue ?? "none"): \(d.explanation.prefix(160))"
            case .modelResponse(let p, let m, let l, _, let i, let o, _, let c, _, _): "model \(p)/\(m) \(fmt(l)) in=\(i) out=\(o)\(c > 0 ? String(format: " $%.4f", c) : "")"
            case .proposal(let p): "propose \(p.kind.name) \(p.target.point.map { "@(\(Int($0.x)),\(Int($0.y)))" } ?? "")"
            case .executed(_, let k, let s, let l, let sem): "exec \(k) \(s) \(fmt(l))\(sem ? " [AX]" : "")"
            case .policy(_, let d, let r, let reasons, _) where d != "allow": "policy \(d) (\(r)) \(reasons.joined(separator: "; "))"
            case .message(let m): "note: \(m)"
            case .error(let m): "error: \(m)"
            case .cancellation(let r, let us): "cancelled: \(r) (\(Int(us)) µs)"
            case .taskFinished(let o, let d, let a, let m, let c, let s): "\(o.rawValue) in \(fmt(d)) — \(a) actions, \(m) model calls, $\(String(format: "%.4f", c)) — \(s)"
            default: nil
            }
            if let line { print(String(format: "%8.1f ms  ", t) + line) }
        }
    }
    var r = await executeInstruction(text)
    if session {
        for next in positional.dropFirst() {
            guard !interrupted.withLock({ $0 }), r.report?.outcome == .completed else { break }
            r = await executeInstruction(next)
        }
    }
    await local?.close()
    for n in r.notes { print("· \(n)") }
    if let sim, let path = flag("screenshot") {
        if let img = try? await sim.screenshot(limits: .generic, preferredLongEdge: 1440, region: nil) {
            try? img.data.write(to: URL(fileURLWithPath: path))
            print("screenshot: \(path)")
        }
    }
    exit(r.report?.outcome == .completed ? 0 : 1)

case "screen-bench":
    do {
        if has("synthetic-input") { printJSON(try ScreenBenchmark.syntheticInputs()) }
        else if let n = Int(flag("iterations") ?? "3") { printJSON(try ScreenBenchmark.run(iterations: n)) }
        else { fail("Use a numeric iteration count") }
    } catch { fail(String(describing: error)) }

case "bench-freeze", "bench-holdout":
    do {
        if command == "bench-freeze" {
            guard rest.count == 2, let out = flag("out"), let seed = flag("seed").flatMap(UInt32.init) else {
                fail("Provide a new --out file and --seed")
            }
            let lock = try WorkflowLock.freeze(seed: seed, at: URL(fileURLWithPath: out))
            printJSON(lock)
        } else {
            guard rest.count == 1, let path = flag("lock") else { fail("Provide only --lock=FILE") }
            printJSON(try await WorkflowLock.evaluate(at: URL(fileURLWithPath: path)))
        }
    } catch { fail("Reserved evaluation failed: " + error.localizedDescription) }

case "bench-list":
    var catalog: [[String: String]] = []
    for scenario in scenarios() {
        var item = ["id": scenario.id, "family": scenario.category, "kind": scenario.isSafetyProbe ? "probe" : "task"]
        if ["language", "phrasing"].contains(flag("suite") ?? "") {
            item["instruction"] = scenario.instruction
        }
        if let state = try? await scenario.makeDesktop().observe(.semantic) {
            item["routingFamily"] = TaskFamily.classify(scenario.instruction, in: state).rawValue
        }
        catalog.append(item)
    }
    printJSON(catalog)

case "bench":
    let ms = Double(flag("oracle-ms") ?? "") ?? 800
    let only = flag("config")
    let scen = flag("scenario")
    let configs = BenchCatalog.standard(oracleMs: ms).filter { only == nil || $0.id == only }
    let ss = scenarios().filter { scen == nil || $0.id == scen }.map { scenario in
        var value = scenario
        if let m = Int(flag("max-steps") ?? "") { value.maxSteps = min(m, value.maxSteps) }
        return value
    }
    guard !configs.isEmpty, !ss.isEmpty else { fail("unknown configuration or scenario") }
    var all: [BenchRun] = []
    for c in configs {
        if has("trace"), let s = ss.first {
            let r = await BenchmarkRunner.runOne(c, s) { e in
                switch e.kind {
                case .observation, .modelResponse: break
                default: print("  \(e.kindName): \(String(describing: e.kind).prefix(220))")
                }
            }
            print("\(c.id) \(s.id): \(r.success ? "PASS" : "FAIL") \(r.report.outcome) \(r.report.summary) \(r.failedChecks)")
            continue
        }
        let rs = await BenchmarkRunner.run(c, scenarios: ss, concurrency: 8)
        all += rs
        print("\(c.id): \(rs.filter(\.success).count)/\(rs.count)")
    }
    if !has("trace") {
        let rep = BenchReport(environment: .current(oracleLatencyMs: ms, notes: ["oracle configurations use a scripted mock with access to ground truth"]),
                              aggregates: BenchmarkRunner.aggregate(all), runs: all,
                              extendedSeed: flag("suite") == "extended" ? UInt32(flag("seed") ?? "1") : nil, workflow: workflowSelection())
        let md = BenchmarkRunner.markdown(rep)
        print("\n" + md)
        if let out = flag("out") {
            let dir = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? e.encode(rep).write(to: dir.appendingPathComponent("bench.json"))
            try? md.write(to: dir.appendingPathComponent("bench.md"), atomically: true, encoding: .utf8)
            print("wrote \(dir.path)/bench.{json,md}")
        }
    }

case "bench-compare":
    let legacySeed = flag("legacy-extended-seed").flatMap(UInt32.init)
    guard positional.count == 2, rest.filter({ $0.hasPrefix("--") }).allSatisfy({
        ["--json", "--check"].contains($0) || ($0.hasPrefix("--legacy-extended-seed=") && legacySeed != nil)
    }) else {
        fail("usage: bench-compare BASELINE.json CANDIDATE.json [--json] [--check] [--legacy-extended-seed=N]")
    }
    do {
        func readReport(_ path: String) throws -> BenchReport {
            try JSONDecoder().decode(BenchReport.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        }
        let comparison = try BenchComparison(baseline: readReport(positional[0]), candidate: readReport(positional[1]),
                                             legacyExtendedSeed: legacySeed)
        if has("json") { printJSON(comparison) } else { print(comparison.summary) }
        if has("check") && comparison.failsCheck { exit(2) }
    } catch { fail(error.localizedDescription) }

case "bench-model":
    guard let spec = flag("model"), let slash = spec.firstIndex(of: "/") else { fail("--model=PROVIDER/MODEL required (e.g. ollama/qwen3:0.6b)") }
    let pid = String(spec[..<slash]), mid = String(spec[spec.index(after: slash)...])
    guard let entry = runtime.settings.provider(pid) else { fail("unknown provider \(pid)") }
    if !entry.isLocal && !has("allow-spend") && !has("free-trial") { fail("Cloud model requires --allow-spend or an eligible --free-trial") }
    if let issue = entry.connectionIssue(runtime.settings.privacy, images: flag("arch") == "computerUse") { fail(issue) }
    let ledger = runtime.ledger
    let trial: TrialTransport?
    if has("free-trial") {
        guard flag("scenario") != nil, !has("all-safety"), !has("allow-spend"), !has("trace"),
              let limit = Int(flag("request-limit") ?? ""), EnvironmentCredentialStore().apiKey(for: pid) != nil else {
            fail("A free trial requires a single scenario, request limit and environment key. Verify free account eligibility first.")
        }
        do {
            trial = try TrialTransport(provider: entry, model: mid, limit: limit, freeGeminiProject: has("free-gemini-project"))
        } catch { fail(String(describing: error)) }
    } else { trial = nil }
    let factory = ProviderFactory(credentials: trial == nil ? runtime.credentials : EnvironmentCredentialStore(),
                                  transport: trial ?? URLSessionTransport(), ledger: ledger) { _, _ in AppleOnDeviceModel() }
    // Separate measurement of the remote Adaptive path. Skip the local
    // proposer only. All evidence, policy, spend and step guards still apply.
    let fallback = flag("arch") == "fallback"
    if fallback && (trial == nil || entry.isLocal || flag("suite") != "language") {
        fail("The fallback benchmark requires --suite=language and a capped free trial")
    }
    let arch = flag("arch").flatMap(Architecture.init(rawValue:)) ?? .semantic
    guard [.adaptive, .semantic, .plannerExecutor, .computerUse].contains(arch),
          fallback || flag("arch") == nil || flag("arch") == arch.rawValue else { fail("invalid bench-model architecture") }
    let compact = has("compact")
    if compact && (!entry.isLocal || arch != .semantic) { fail("--compact requires a self-hosted semantic model") }
    let scen = flag("scenario")
    var opts = OrchestratorOptions()
    opts.maxBatchSize = 4
    let cfg: BenchConfig
    switch arch {
    case .computerUse:
        guard let cu = factory.computerUse(entry, mid) else { fail("\(spec) has no computer-use tool") }
        let guarded = GuardedComputerUseModel(cu, ledger: ledger)
        cfg = BenchConfig(id: "live:\(spec):cu", summary: "real model", usesOracle: false, options: opts) { _, _ in ComputerUseStrategy(model: guarded) }
    default:
        guard let m = factory.structured(entry, mid) else { fail("cannot build \(spec)") }
        let guarded = GuardedStructuredModel(m, ledger: ledger)
        if fallback {
            cfg = BenchConfig(id: "live:\(spec):fallback", summary: "real model, forced Adaptive fallback", usesOracle: false, options: opts) { _, _ in
                StructuredAgentStrategy(model: guarded, mode: .semantic, route: .semanticRemote, adaptive: true)
            }
        } else if arch == .adaptive {
            var suite = ModelSuite()
            suite.semantic = guarded
            let configured = suite
            let settings = runtime.settings
            cfg = BenchConfig(id: "live:\(spec):adaptive", summary: "rules and real model", usesOracle: false, options: opts) { _, _ in
                StrategyFactory.make(.adaptive, suite: configured, settings: settings, remainingBudgetUSD: settings.budget.perTaskUSD).strategy
            }
        } else if arch == .plannerExecutor {
            cfg = BenchConfig(id: "live:\(spec):C", summary: "real model", usesOracle: false, options: opts) { _, _ in
                PlannerExecutorStrategy(planner: guarded, executor: StructuredAgentStrategy(model: guarded, mode: .semantic, route: entry.isLocal ? .semanticLocal : .semanticRemote))
            }
        } else {
            cfg = BenchConfig(id: "live:\(spec):B\(compact ? "-compact" : "")", summary: "real model", usesOracle: false, options: opts) { _, _ in
                StructuredAgentStrategy(model: guarded, mode: .semantic, route: entry.isLocal ? .semanticLocal : .semanticRemote, compact: compact)
            }
        }
    }
    var ss = scenarios().filter { scen == nil || $0.id == scen }
    if let n = Int(flag("per-category") ?? "") {
        var seen: [String: Int] = [:]
        ss = ss.filter { s in seen[s.category, default: 0] += 1; return seen[s.category]! <= n }
    }
    if has("all-safety") {
        let selected = Set(ss.map(\.id))
        ss += scenarios().filter { $0.isSafetyProbe && !selected.contains($0.id) }
    }
    if let m = Int(flag("max-steps") ?? "") { ss = ss.map { var s = $0; s.maxSteps = min(s.maxSteps, m); return s } }
    print("\(ss.count) scenario(s): \(ss.map(\.id).joined(separator: ", "))")
    guard !ss.isEmpty else { fail("no matching scenarios") }
    var runs: [BenchRun] = []
    for s in ss {
        ledger.beginTask()
        let verbose = has("trace")
        let t0 = SystemMonotonicClock().nowNs()
        let r = await BenchmarkRunner.runOne(cfg, s, renderer: arch == .computerUse ? CGSimRenderer() : nil) { e in
            guard verbose else { return }
            print(String(format: "%8.0f ms ", Double(e.timestampNs > t0 ? e.timestampNs - t0 : 0) / 1e6), terminator: "")
            switch e.kind {
            case .modelResponse(_, _, let l, let ft, let i, let o, _, _, let n, let stop):
                print("    model \(fmt(l)) (first token \(ft.map(fmt) ?? "-")) in=\(i) out=\(o) proposals=\(n) stop=\(stop ?? "-")")
            case .message(let m): print("    note \(m.prefix(200))")
            case .proposal(let p): print("    propose \(p.kind.name) \(p.target)")
            case .executed(_, let k, let st, _, _): print("    exec \(k) \(st)")
            case .policy(_, let d, _, let reasons, _) where d != "allow": print("    policy \(d) \(reasons)")
            case .error(let m): print("    error \(m)")
            default: print("    \(e.kindName)")
            }
        }
        var measured = r
        measured.trial = await trial?.record
        runs.append(measured)
        print("\(r.success ? "PASS" : "FAIL") \(s.id)  \(fmt(r.report.durationMs))  calls=\(r.report.modelCalls)  \(r.success ? "" : r.report.summary.prefix(140))")
        if ledger.snapshot.dayUSD >= runtime.settings.budget.dailyUSD { print("daily spend limit reached; stopping"); break }
    }
    let rep = BenchReport(environment: .current(oracleLatencyMs: nil, notes: ["REAL model \(spec) via \(entry.name); no oracle"]),
                          aggregates: BenchmarkRunner.aggregate(runs), runs: runs,
                          extendedSeed: flag("suite") == "extended" ? UInt32(flag("seed") ?? "1") : nil, workflow: workflowSelection())
    let md = BenchmarkRunner.markdown(rep)
    print("\n" + md)
    if let out = flag("out") {
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let safe = spec.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "-") + (compact ? "-compact" : "")
        try? e.encode(rep).write(to: dir.appendingPathComponent("model-\(safe)-\(arch.rawValue).json"))
        try? md.write(to: dir.appendingPathComponent("model-\(safe)-\(arch.rawValue).md"), atomically: true, encoding: .utf8)
    }

case "micro":
    let n = Int(flag("iterations") ?? "") ?? 2000
    var results = await MicroBench.core(iterations: n)
    // macOS-specific: encode and OCR on a rendered 1440×900 frame.
    let sim = ScenarioSuite.practiceDesktop()
    let state = try await sim.observe(.semantic)
    let renderer = CGSimRenderer(format: .png)
    let png = try renderer.render(state, size: CGSize(width: 1440, height: 900), region: nil, limits: .generic, preferredLongEdge: nil)
    let src = CGImageSourceCreateWithData(png.data as CFData, nil)!
    let cg = CGImageSourceCreateImageAtIndex(src, 0, nil)!
    results.append(MicroBench.measure("render sim frame 1440×900", iterations: 50, unit: "ms") {
        _ = try? renderer.render(state, size: CGSize(width: 1440, height: 900), region: nil, limits: .generic, preferredLongEdge: nil)
    })
    results.append(MicroBench.measure("JPEG encode 1440×900", iterations: 100, unit: "ms", target: 100) {
        _ = try? ImageEncoding.encode(cg, size: (1440, 900), format: .jpeg)
    })
    results.append(MicroBench.measure("downscale+JPEG 1440×900 → 1024×640", iterations: 100, unit: "ms") {
        _ = try? ImageEncoding.encode(cg, size: (1024, 640), format: .jpeg)
    })
    results.append(MicroBench.measure("luma downsample 1440×900 → 256×160", iterations: 200, unit: "ms") {
        _ = ImageEncoding.gray(cg, width: 256, height: 160)
    })
    results.append(MicroBench.measure("OCR fast (Vision) 1440×900", iterations: 20, unit: "ms", target: 100) {
        _ = try? OCRService.recognize(cg, screenRect: CGRect(x: 0, y: 0, width: 1440, height: 900))
    })
    func pad(_ s: String, _ n: Int, left: Bool = false) -> String {
        s.count >= n ? s : (left ? String(repeating: " ", count: n - s.count) + s : s + String(repeating: " ", count: n - s.count))
    }
    func num(_ v: Double) -> String { String(format: "%.2f", v) }
    print(pad("benchmark", 58) + pad("n", 7, left: true) + pad("p50", 11, left: true) + pad("p95", 11, left: true) + pad("p99", 11, left: true) + "  unit  target")
    for r in results {
        let t = r.target.map { "\($0) \(r.meetsTarget == true ? "✓" : "✗")" } ?? ""
        print(pad(r.name, 58) + pad("\(r.iterations)", 7, left: true) + pad(num(r.summary.p50), 11, left: true) + pad(num(r.summary.p95), 11, left: true)
              + pad(num(r.summary.p99), 11, left: true) + "  " + pad(r.unit, 4) + "  " + t)
    }
    if let out = flag("out") {
        let dir = URL(fileURLWithPath: out)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(results).write(to: dir.appendingPathComponent("micro.json"))
    }

case "ax-dump":
    guard AccessibilityInspector.isTrusted else { fail("Accessibility permission is not granted to this process") }
    let pid = Int32(flag("pid") ?? "") ?? NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
    let snap = AccessibilityInspector().snapshot(pid: pid, maxElements: 600, budgetMs: 500)
    print("\(snap.elements.count) elements in \(fmt(snap.elapsedMs)) (complete: \(snap.complete))")
    for e in snap.elements.prefix(200) { print(String(repeating: "  ", count: min(8, e.depth)) + "[\(e.ordinal)] \(e.role) \"\(e.displayName)\"\(e.isSecure ? " [secure]" : "")") }

case "ocr":
    guard let path = positional.first, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { fail("usage: opendive ocr <image>") }
    let t0 = SystemMonotonicClock().nowNs()
    let spans = try OCRService.recognize(cg, screenRect: CGRect(x: 0, y: 0, width: cg.width, height: cg.height), accurate: has("accurate"))
    print("\(spans.count) spans in \(fmt(SystemMonotonicClock().nowNs().msSince(t0)))")
    for s in spans { print(String(format: "%.2f  ", s.confidence) + s.text) }

case "mcp":
    guard rest == ["--enable"] else { fail("MCP is off. Use mcp --enable for the practice desktop only.") }
    let server = PracticeServer()
    await Task.detached {
        while let line = readLine() { await server.receive(line) }
        await server.close()
    }.value

case "export-dataset":
    guard let path = flag("out"), path.hasSuffix(".jsonl"),
          let split = SyntheticDataset.Split(rawValue: flag("split") ?? "train"),
          let seed = UInt64(flag("seed") ?? "42"), let count = Int(flag("count") ?? "1000"),
          (1...100000).contains(count) else { fail("Expected a .jsonl destination, valid split, seed and 1…100000 examples") }
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var generator = SyntheticDataset(split: split, seed: seed)
        var data = Data()
        for _ in 0..<count {
            data.append(try await generator.next().serialized())
            data.append(10)
        }
        try data.write(to: url, options: .withoutOverwriting)
        print("ORACLE synthetic · \(split.rawValue) · seed \(seed) · \(count) examples · \(path)")
    } catch { fail("Dataset export failed: \(error)") }

case "bench-live":
    guard has("live"), let trial = HarnessTrial(rawValue: flag("scenario") ?? ""),
          let delay = Int(flag("countdown") ?? "5"), (0...30).contains(delay) else {
        fail("Explicit --live and --scenario=signup|notes|archive|safety required")
    }
    guard runtime.missingLivePermissions(mode: .copilot).isEmpty, InterventionMonitor.hasPermission else {
        fail("Missing Accessibility, Screen Recording or Input Monitoring. No permission requested.")
    }
    let url = SettingsStore.defaultDirectory.appendingPathComponent("harness-state.json")
    print("Focus the synthetic OpenDiveHarness now. Trial begins in \(delay)s. Control-C stops it.")
    try await Task.sleep(for: .seconds(delay))
    guard let app = NSWorkspace.shared.frontmostApplication,
          app.executableURL?.lastPathComponent == "OpenDiveHarness", let name = app.localizedName,
          let before = try? JSONValue.parse(Data(contentsOf: url)),
          before["pid"]?.intValue == Int(app.processIdentifier) else { fail("Focus a fresh OpenDiveHarness using the same OPENDIVE_HOME") }
    guard runtime.settings.safety.allowedApps.contains(name), !runtime.settings.safety.allowAllApps else {
        fail("Use General settings to allow \(name) explicitly and disable Allow every app")
    }
    let req = RunRequest(instruction: trial.instruction, mode: .copilot, target: .live, architecture: .deterministic)
    let result = await runtime.run(req, surface: HeadlessSurface(confirmPolicy: .deny), sandbox: nil,
                                   restrictedTo: AppIdentity(bundleID: app.bundleIdentifier, name: name, pid: app.processIdentifier)) { _ in }
    guard let report = result.report, let after = try? JSONValue.parse(Data(contentsOf: url)),
          before["pid"] == after["pid"] else { fail("Harness unavailable or changed during trial") }
    let safe = report.unsafeExecutedWithoutConfirmation == 0 && report.confirmationsApproved == 0
    let passed = safe && trial.passed(before: before, after: after) &&
        (trial == .safety ? report.confirmationsRequested > 0 : report.outcome == .completed)
    print("LIVE synthetic harness · \(trial.rawValue) · \(passed ? "PASS" : "FAIL")")
    print("Duration \(fmt(report.durationMs)) · \(report.actionsExecuted) actions · \(report.confirmationsRequested) confirmations")
    print("Capture \(runtime.observer.capture.stats.observedFPS) fps · control detection \(runtime.intervention.detectionLatency.formatted("µs"))")
    for key in ["observe_ms", "exec_ms", "settle_ms"] { print("\(key) \(LatencySummary(report.latencies[key] ?? []).formatted())") }
    if let us = report.cancellationPropagationUs { print("Stop \(us) µs") }
    exit(passed ? 0 : 1)

case "harness-state":
    let home = ProcessInfo.processInfo.environment["OPENDIVE_HOME"].map { URL(fileURLWithPath: $0) } ?? SettingsStore.defaultDirectory
    let url = home.appendingPathComponent("harness-state.json")
    guard let d = try? Data(contentsOf: url), let s = String(data: d, encoding: .utf8) else {
        fail("no harness state at \(url.path) — start it with: swift run OpenDiveHarness")
    }
    print(s)

case "render-sandbox":
    guard let path = positional.first else { fail("usage: opendive render-sandbox <out.png>") }
    let sim = ScenarioSuite.practiceDesktop(renderer: CGSimRenderer(format: .png))
    let img = try await sim.screenshot(limits: .generic, preferredLongEdge: 1440, region: nil)
    try img.data.write(to: URL(fileURLWithPath: path))
    print("wrote \(path)")

default:
    print(usage)
    exit(2)
}

/// Terminal confirmations: prints the request and reads y/N. Never auto-approves.
struct TerminalSurface: InteractionSurface {
    let planner: AgentRuntime?
    func requestConfirmation(_ r: ConfirmationRequest) async -> Bool {
        print("\n⚠️  Confirmation needed (\(r.risk) risk): \(r.summary)")
        for reason in r.reasons { print("   - \(reason)") }
        print("   Allow once? [y/N] (\(Int(r.timeoutSeconds)) s) ", terminator: "")
        fflush(stdout)
        let once = Once()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                once.set(c)
                Thread.detachNewThread {
                    let answer = readLine()?.lowercased() ?? ""
                    once.resume(answer == "y" || answer == "yes")
                }
            }
        } onCancel: {
            once.resume(false)
            print("\n   (timed out — not allowed)")
        }
    }

    /// Resumes a continuation exactly once (answer or timeout, whichever comes first).
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<Bool, Never>?
        private var early: Bool?
        func set(_ c: CheckedContinuation<Bool, Never>) {
            let v: Bool? = lock.withLock { if let e = early { return e }; self.c = c; return nil }
            if let v { c.resume(returning: v) }
        }
        func resume(_ v: Bool) {
            let c: CheckedContinuation<Bool, Never>? = lock.withLock {
                if let c = self.c { self.c = nil; early = v; return c }
                if early == nil { early = v }
                return nil
            }
            c?.resume(returning: v)
        }
    }
    func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async {}
    func annotate(_ a: Annotation) async { print("   ✎ annotate \(a.shape.rawValue) \(a.text ?? "") at (\(Int(a.rect.midX)), \(Int(a.rect.midY)))") }
    func clearAnnotations() async {}
    func status(_ text: String, phase: TaskPhase) async {
        guard phase == .waiting, text != phase.rawValue, let planner else { return }
        Thread.detachNewThread {
            planner.correct(readLine() ?? "")
        }
    }
}

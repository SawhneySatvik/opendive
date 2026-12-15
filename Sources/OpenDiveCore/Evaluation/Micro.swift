import Foundation
import CoreGraphics

public struct MicroResult: Codable, Sendable {
    public var name: String
    public var unit: String
    public var iterations: Int
    public var summary: LatencySummary
    public var target: String?
    public var meetsTarget: Bool?
}

/// Microbenchmarks for the hot paths that bound interactive latency. Platform-neutral parts
/// run here; capture/encode/OCR benchmarks live in the macOS layer (CLI).
public enum MicroBench {
    public static func measure(_ name: String, iterations: Int, unit: String = "µs", target: Double? = nil,
                               _ body: () throws -> Void) rethrows -> MicroResult {
        let clock = SystemMonotonicClock()
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for _ in 0..<min(20, iterations) { try body() }  // warm-up
        for _ in 0..<iterations {
            let t0 = clock.nowNs()
            try body()
            let ns = Double(clock.nowNs() - t0)
            samples.append(unit == "ms" ? ns / 1e6 : ns / 1e3)
        }
        let s = LatencySummary(samples)
        return MicroResult(name: name, unit: unit, iterations: iterations, summary: s,
                           target: target.map { "p95 < \($0) \(unit)" }, meetsTarget: target.map { s.p95 < $0 })
    }

    public static func core(iterations n: Int = 2000) async -> [MicroResult] {
        var out: [MicroResult] = []
        let sim = ScenarioSuite.practiceDesktop()
        let state = (try? await sim.observe(.semantic)) ?? DesktopState(version: 0, capturedAtNs: 0, displays: [], frontmostApp: nil,
                                                                       focusedWindow: nil, windows: [], elements: [], ocr: [], frame: nil,
                                                                       accessibilityComplete: false, sources: [], timings: [:])
        let target = state.elements.first { $0.isActionable }
        let session = UUID(), task = UUID()
        let proposal = ActionProposal(sessionID: session, taskID: task, generation: 1, observationVersion: state.version,
                                      kind: .press, target: target.map { .element(ElementRef($0)) } ?? .none, targetApp: state.frontmostApp,
                                      source: .deterministic(rule: "bench"))
        var policy = PolicyEngine(grant: SessionGrant(mode: .autonomous, allowedApps: ["*"], maxActionsPerSecond: 1e9))
        let ctx = PolicyContext(grant: SessionGrant(mode: .autonomous, allowedApps: ["*"], maxActionsPerSecond: 1e9), currentGeneration: 1,
                                authorityActive: true, currentState: state, nowNs: 0)
        out.append(measure("policy.evaluate", iterations: n, target: 1000) { _ = policy.evaluate(proposal, context: ctx) })

        let router = AdaptiveRouter(profiles: [
            RouteProfile(route: .deterministic, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 5, costPerStepUSD: 0, priorSuccesses: 9, priorFailures: 1),
            RouteProfile(route: .semanticLocal, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 1800, costPerStepUSD: 0, priorSuccesses: 6, priorFailures: 4),
            RouteProfile(route: .semanticRemote, available: true, isRemote: true, requiresVision: false, priorLatencyMs: 1400, costPerStepUSD: 0.003, priorSuccesses: 8.5, priorFailures: 1.5),
            RouteProfile(route: .visualRemote, available: true, isRemote: true, requiresVision: true, priorLatencyMs: 2600, costPerStepUSD: 0.012, priorSuccesses: 8, priorFailures: 2),
        ])
        let features = RoutingFeatures(intentConfidence: 0.5, semanticCoverage: 0.9, elementCount: 120)
        out.append(measure("router.decide", iterations: n, target: 1000) { _ = router.decide(features) })

        var rng = SplitMix64(seed: 3)
        let a = GrayImage(width: 256, height: 160, pixels: (0..<(256 * 160)).map { _ in UInt8(truncatingIfNeeded: rng.next()) })
        var bpx = a.pixels
        for i in 0..<2000 { bpx[i] = 255 &- bpx[i] }
        let b = GrayImage(width: 256, height: 160, pixels: bpx)
        var det = FrameChangeDetector()
        var flip = false
        out.append(measure("frame.signature+diff (256×160)", iterations: n, target: 2000) {
            flip.toggle()
            let img = flip ? a : b
            _ = det.ingest(TileSignature(image: img, cols: 32, rows: 20), hash: PerceptualHash.dHash(img))
        })
        out.append(measure("frame.dHash", iterations: n) { _ = PerceptualHash.dHash(a) })
        out.append(measure("intent.parse", iterations: n) { _ = IntentParser.parse("open Notes, click New Note and type \"hello\" into the body") })
        // A realistic-size prompt: the busiest scenario screen.
        var big = state
        for sc in ScenarioSuite.all {
            let d = sc.makeDesktop()
            if let st = try? await d.observe(.semantic), st.elements.count > big.elements.count { big = st }
        }
        // Real accessibility trees are larger than the simulated screens: add a synthetic
        // 500-element tree (mixed roles, realistic names) to measure grounding at scale.
        let roles = ["AXButton", "AXStaticText", "AXTextField", "AXRow", "AXCheckBox", "AXLink", "AXMenuItem", "AXGroup"]
        let words = ["Inbox", "Archive", "Reply", "Forward", "Quarterly", "Report", "Settings", "Profile", "Search", "Filter",
                     "Download", "Share", "Delete", "Rename", "Calendar", "Invite", "Meeting", "Notes", "Project", "Budget"]
        var synth = big.elements
        var g = SplitMix64(seed: 11)
        while synth.count < 500 {
            let i = synth.count
            let name = (0..<Int(1 + g.next() % 3)).map { _ in words[Int(g.next() % UInt64(words.count))] }.joined(separator: " ") + " \(i)"
            let role = roles[i % roles.count]
            synth.append(UIElementSnapshot(id: ElementID("synth.\(i)"), ordinal: i, role: role, title: name,
                                           frame: CGRect(x: Double(i % 40) * 30, y: Double(i / 40) * 22, width: 28, height: 20),
                                           actions: role == "AXStaticText" || role == "AXGroup" ? [] : ["AXPress"]))
        }
        big.elements = synth
        let bigState = big
        out.append(measure("prompt.render (\(bigState.elements.count) elements)", iterations: n) { _ = StateRenderer.render(bigState) })
        let phrase = bigState.elements.last(where: { $0.isActionable })?.displayName ?? "Save"
        out.append(measure("element.match (\(bigState.elements.count) elements)", iterations: n, target: 10_000) {
            _ = ElementMatcher.bestMatch(for: phrase, in: bigState.elements)
        })
        out.append(measure("sim.observe", iterations: max(200, n / 10), unit: "µs") {
            let sem = DispatchSemaphore(value: 0)
            Task { _ = try? await sim.observe(.semantic); sem.signal() }
            sem.wait()
        })
        out.append(await stopPropagation(samples: 200))
        out.append(contentsOf: await pipelineOverhead())
        return out
    }

    /// Time from `stop()` until an executing action loop observes it at its next gate check
    /// (the loop checks between primitive events, as the macOS backend does between keystrokes).
    public static func stopPropagation(samples: Int) async -> MicroResult {
        let clock = SystemMonotonicClock()
        var values: [Double] = []
        for _ in 0..<samples {
            let auth = CancellationAuthority()
            let gen = auth.grant()
            let gate = ExecutionGate(authority: auth, generation: gen)
            let observed = Task { () -> UInt64 in
                while true {
                    do { try gate.check() } catch { return clock.nowNs() }
                    try? await Task.sleep(nanoseconds: 4_000_000)  // ~ one keystroke interval
                }
            }
            try? await Task.sleep(nanoseconds: UInt64.random(in: 1_000_000...9_000_000))
            let t0 = clock.nowNs()
            auth.stop(reason: "bench")
            let t1 = await observed.value
            values.append(Double(t1 - t0) / 1e3)
        }
        let s = LatencySummary(values)
        return MicroResult(name: "stop → executing loop halts (4 ms check interval)", unit: "µs", iterations: samples, summary: s,
                           target: "p95 < 50000 µs", meetsTarget: s.p95 < 50_000)
    }

    /// Orchestration overhead between a proposal and its dispatch to the backend (freshness
    /// revalidation + policy + gate), measured on real tasks in the simulator.
    public static func pipelineOverhead() async -> [MicroResult] {
        let clock = SystemMonotonicClock()
        _ = clock
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var proposals: [UUID: UInt64] = [:]
            var overheads: [Double] = []
        }
        let box = Box()
        var o = OrchestratorOptions()
        o.maxBatchSize = 1
        o.cursor = CursorMotion(speed: .instant)
        let cfg = BenchConfig(id: "pipeline", summary: "", usesOracle: false, options: o, simConfig: SimConfig()) { _, _ in DeterministicStrategy() }
        for s in ScenarioSuite.all where !s.isSafetyProbe {
            _ = await BenchmarkRunner.runOne(cfg, s) { e in
                box.lock.withLock {
                    switch e.kind {
                    case .proposal(let p): box.proposals[p.id] = e.timestampNs
                    case .executed(let id, _, let status, let latency, _):
                        if status == "ok", let t = box.proposals[id] { box.overheads.append(Double(e.timestampNs - t) / 1e6 - latency) }
                    default: break
                    }
                }
            }
        }
        let s = LatencySummary(box.lock.withLock { box.overheads })
        return [MicroResult(name: "proposal → dispatch overhead (freshness + policy + gate)", unit: "ms", iterations: s.count, summary: s,
                            target: "p95 < 20 ms", meetsTarget: s.p95 < 20)]
    }
}

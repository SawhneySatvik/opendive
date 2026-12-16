import Foundation
import CoreGraphics
import Synchronization

/// ORACLE MOCKS — for harness ablations only.
///
/// These "models" replay a scenario's expert solution behind the real provider protocols
/// (`ComputerUseModel`, `StructuredModel`) with a synthetic latency profile. Because their
/// decisions are perfect, differences between runs isolate *harness* effects — number of model
/// turns, screenshot round trips, fixed sleeps versus settle detection, batching, stale-observation
/// handling — from model intelligence. Results produced with them are always labelled "oracle".
public struct OracleConfig: Sendable, Hashable {
    /// Actions per model turn (1 = classic one-action-per-turn loop).
    public var batchSize = 1
    /// Emit an explicit `screenshot` call after each batch (classic loop; the model must look).
    public var requestScreenshots = true
    /// Classic one-call-per-turn loop: the screenshot is requested in its own model turn after
    /// each action turn (no parallel tool calls).
    public var separateScreenshotTurns = false
    public var latency = LatencyProfile(medianMs: 2500, sigma: 0.25, seed: 11)
    public init() {}
}

/// Translates oracle steps into concrete native computer-use actions on the simulator.
public final class OracleComputerUseModel: ComputerUseModel, @unchecked Sendable {
    let sim: SimDesktop
    let steps: [OracleStep]
    let dismissKeys: [String]
    let config: OracleConfig
    let name: String

    public init(sim: SimDesktop, scenario: SimScenario, config: OracleConfig, name: String = "oracle-cu") {
        self.sim = sim
        self.steps = scenario.oracle
        self.dismissKeys = scenario.disturbances.compactMap(\.dismissKey)
        self.config = config
        self.name = name
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = true; c.nativeComputerUse = true; c.actionBatching = config.batchSize > 1
        return ModelDescriptor(provider: "oracle", model: name, capabilities: c, pricing: nil, imageLimits: .claudeHighRes,
                               isLocal: true, notes: "ORACLE mock for harness ablations; synthetic latency")
    }

    public func makeSession(system: String) -> any ComputerUseSession {
        OracleCUSession(model: self)
    }
}

final class OracleCUSession: ComputerUseSession, @unchecked Sendable {
    let m: OracleComputerUseModel
    private struct State {
        var index = 0
        var space: ImageSpace?
        var callStep: [String: Int] = [:]
        var rng: SplitMix64
        var turn = 0
        var needShot = false
    }
    private let state: Mutex<State>

    init(model: OracleComputerUseModel) {
        m = model
        state = Mutex(State(rng: SplitMix64(seed: model.config.latency.seed)))
    }

    func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn {
        state.withLock { $0.space = screenshot.space }
        return try await plan()
    }

    func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn {
        state.withLock { st in
            for r in results { if let img = r.image { st.space = img.space } }
            // Advance past steps whose calls all succeeded; stop at the first failure.
            var done: [Int: Bool] = [:]
            for r in results {
                guard let s = st.callStep[r.callID], s >= 0 else { continue }
                let ok: Bool = if case .ok = r.status { true } else { false }
                done[s] = (done[s] ?? true) && ok
            }
            var i = st.index
            while done[i] == true { i += 1 }
            st.index = i
            st.callStep = [:]
        }
        return try await plan()
    }

    private func plan() async throws -> ComputerTurn {
        let ms = state.withLock { st -> Double in st.turn += 1; return m.config.latency.sample(&st.rng) }
        try await simulatedDelay(ms: ms)
        let latency = ModelLatency(totalMs: ms, firstTokenMs: ms * 0.55, firstActionMs: ms * 0.8)
        guard let space = state.withLock({ $0.space }) else { throw ProviderError.invalidResponse("oracle has no screenshot") }
        var calls: [ComputerCall] = []
        var map: [String: Int] = [:]
        func center(_ key: String) async -> CGPoint? {
            guard let r = await m.sim.frame(ofKey: key) else { return nil }
            return space.toImage(CGPoint(x: r.midX, y: r.midY))
        }
        func add(_ a: ComputerAction, step: Int) {
            let id = "o\(state.withLock { $0.turn })_\(calls.count)"
            calls.append(ComputerCall(id: id, action: a))
            map[id] = step
        }

        if m.config.separateScreenshotTurns, state.withLock({ $0.needShot }) {
            state.withLock { $0.needShot = false; $0.callStep = [:] }
            let id = "o\(state.withLock { $0.turn })_shot"
            return ComputerTurn(calls: [ComputerCall(id: id, action: .screenshot)], text: "", finished: false, stopReason: "tool_use",
                                usage: ModelUsage(inputTokens: 1500, outputTokens: 20), latency: latency, pendingSafetyChecks: [])
        }
        // Unexpected dialogs first.
        if let d = await m.sim.visibleDismiss(m.dismissKeys), let p = await center(d) {
            add(.click(at: p, button: .left, count: 1, modifiers: []), step: -1)
        } else {
            let start = state.withLock { $0.index }
            if start >= m.steps.count {
                return ComputerTurn(calls: [], text: "The task is complete.", finished: true, stopReason: "end_turn",
                                    usage: ModelUsage(inputTokens: 1500, outputTokens: 20), latency: latency, pendingSafetyChecks: [])
            }
            for i in start..<min(m.steps.count, start + m.config.batchSize) {
                // A perfect model sees a greyed-out target and waits instead of clicking it.
                if case .press(let k) = m.steps[i], await m.sim.frame(ofKey: k) != nil, !(await m.sim.isEnabled(k)) {
                    if calls.isEmpty { add(.wait(seconds: 0.5), step: -2) }
                    break
                }
                switch m.steps[i] {
                case .press(let k):
                    guard let p = await center(k) else { break }
                    add(.click(at: p, button: .left, count: 1, modifiers: []), step: i)
                case .setValue(let k, let v) where await m.sim.isPopup(k):
                    // Popups: open the menu, look, then pick the item (two turns, like a real model).
                    if let item = await m.sim.openPopupItem(k, value: v), let p = await center(item) {
                        add(.click(at: p, button: .left, count: 1, modifiers: []), step: i)
                    } else if let p = await center(k) {
                        add(.click(at: p, button: .left, count: 1, modifiers: []), step: -2)
                    }
                case .setValue(let k, let v):
                    guard let p = await center(k) else { break }
                    add(.click(at: p, button: .left, count: 3, modifiers: []), step: i)
                    add(.type(v), step: i)
                case .typeInto(let k, let v):
                    guard let p = await center(k) else { break }
                    add(.click(at: p, button: .left, count: 1, modifiers: []), step: i)
                    add(.type(v), step: i)
                case .key(let s):
                    if let c = KeyCombo.parse(s) { add(.key(c, repeatCount: 1), step: i) }
                case .open(let app):
                    add(.key(KeyCombo(key: "space", modifiers: [.command]), repeatCount: 1), step: i)
                    add(.type(app + "\n"), step: i)
                case .scroll(let n):
                    add(.scroll(at: CGPoint(x: space.imageSize.width / 2, y: space.imageSize.height / 2), dx: 0, dy: n, modifiers: []), step: i)
                case .drag(let a, let b):
                    guard let p = await center(a), let q = await center(b) else { break }
                    add(.drag(path: [p, q], modifiers: []), step: i)
                }
                if calls.isEmpty || map.values.contains(-2) { break }  // need to look before continuing
            }
            if calls.isEmpty {
                add(.screenshot, step: -1)
            }
        }
        if m.config.separateScreenshotTurns {
            state.withLock { $0.needShot = true }
        } else if m.config.requestScreenshots, !calls.contains(where: { $0.action == .screenshot }) {
            add(.screenshot, step: -1)
        }
        let imageTokens = ImageSizing.tokens(width: Int(space.imageSize.width), height: Int(space.imageSize.height))
        state.withLock { $0.callStep = map }
        return ComputerTurn(calls: calls, text: "", finished: false, stopReason: "tool_use",
                            usage: ModelUsage(inputTokens: 1500 + imageTokens, outputTokens: 40 * calls.count),
                            latency: latency, pendingSafetyChecks: [])
    }
}

/// Oracle behind the `StructuredModel` protocol: reads the element ids the real prompt shows and
/// answers with the expert step(s). Used for semantic/planner ablations.
public final class OracleStructuredModel: StructuredModel, @unchecked Sendable {
    let sim: SimDesktop
    let steps: [OracleStep]
    let dismissKeys: [String]
    let config: OracleConfig
    let name: String
    private let clarification: Bool
    private let state: Mutex<(index: Int, emitted: Int, rng: SplitMix64)>

    public init(sim: SimDesktop, scenario: SimScenario, config: OracleConfig, name: String = "oracle-structured") {
        self.sim = sim
        self.steps = scenario.oracle
        self.dismissKeys = scenario.disturbances.compactMap(\.dismissKey)
        self.config = config
        self.name = name
        self.clarification = scenario.requiresClarification
        self.state = Mutex((0, 0, SplitMix64(seed: config.latency.seed)))
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.structuredOutput = true
        return ModelDescriptor(provider: "oracle", model: name, capabilities: c, pricing: nil, imageLimits: .generic, isLocal: true,
                               notes: "ORACLE mock for harness ablations; synthetic latency")
    }

    static func leadingOKs(_ text: String) -> Int? {
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("Last batch results: ") }) else { return nil }
        var n = 0
        for item in line.dropFirst("Last batch results: ".count).split(separator: ", ") {
            guard let eq = item.firstIndex(of: "="), item[item.index(after: eq)...].hasPrefix("ok") else { break }
            n += 1
        }
        return n
    }

    static func ordinal(of title: String, in text: String) -> Int? {
        let esc = NSRegularExpression.escapedPattern(for: title)
        guard let re = try? NSRegularExpression(pattern: "^\\[(\\d+)\\] [^\"\\n]*\"\(esc)\"", options: [.anchorsMatchLines]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text) else { return nil }
        return Int(text[r])
    }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        let text = request.messages.last?.text ?? ""
        let ms = state.withLock { st -> Double in
            if let ok = Self.leadingOKs(text), st.emitted > 0 { st.index += min(ok, st.emitted) }
            st.emitted = 0
            return config.latency.sample(&st.rng)
        }
        try await simulatedDelay(ms: ms)
        var actions: [JSONValue] = []
        func act(_ name: String, element: Int? = nil, to: Int? = nil, text: String? = nil, key: String? = nil, dir: String? = nil,
                 amount: Double? = nil, app: String? = nil) -> JSONValue {
            ["action": .string(name), "element": element.map { .number(Double($0)) } ?? .null,
             "to_element": to.map { .number(Double($0)) } ?? .null, "x": .null, "y": .null,
             "text": text.map { .string($0) } ?? .null, "key": key.map { .string($0) } ?? .null,
             "direction": dir.map { .string($0) } ?? .null, "amount": amount.map { .number($0) } ?? .null,
             "app": app.map { .string($0) } ?? .null]
        }
        func ord(_ key: String) async -> Int? {
            guard let t = await sim.title(ofKey: key) else { return nil }
            return Self.ordinal(of: t, in: text)
        }
        var status = "continue"
        var stepsEmitted = 0
        if let d = await sim.visibleDismiss(dismissKeys), let o = await ord(d) {
            actions.append(act("press", element: o))
        } else {
            let start = state.withLock { $0.index }
            if start >= steps.count { status = "done" }
            for i in start..<min(steps.count, start + config.batchSize) where start < steps.count {
                if case .press(let k) = steps[i], await sim.frame(ofKey: k) != nil, !(await sim.isEnabled(k)) {
                    if actions.isEmpty { actions.append(act("wait", amount: 0.5)) }
                    break
                }
                var a: JSONValue?
                switch steps[i] {
                case .press(let k): if let o = await ord(k) { a = act("press", element: o) }
                case .setValue(let k, let v): if let o = await ord(k) { a = act("set_value", element: o, text: v) }
                case .typeInto(let k, let v): if let o = await ord(k) { a = act("type", element: o, text: v) }
                case .key(let s): a = act("key", key: s)
                case .open(let app): a = act("open_app", app: app)
                case .scroll(let n): a = act("scroll", dir: "down", amount: Double(n))
                case .drag(let src, let dst): if let o = await ord(src), let t = await ord(dst) { a = act("drag", element: o, to: t) }
                }
                guard let a else { break }
                actions.append(a)
                stepsEmitted += 1
            }
            if actions.isEmpty && status != "done" { status = "fail" }
        }
        let emitted = stepsEmitted
        state.withLock { $0.emitted = emitted }
        if clarification { status = "ask" }
        let v: JSONValue = ["thought": "oracle", "status": .string(status),
                            "message": .string(clarification ? "Which field do you mean?" : status == "done" ? "Task complete." : status == "fail" ? "target not visible" : ""),
                            "actions": .array(actions)]
        return StructuredResponse(value: v, rawText: v.compactString(),
                                  usage: ModelUsage(inputTokens: text.count / 4, outputTokens: 30 + 25 * actions.count),
                                  latency: ModelLatency(totalMs: ms, firstTokenMs: ms * 0.5))
    }
}

/// Oracle planner: emits the expert solution as canonical step instructions (the same phrasing the
/// real planner prompt asks for), so planner/executor ablations exercise the rule-based executor.
public final class OraclePlannerModel: StructuredModel, @unchecked Sendable {
    let sim: SimDesktop
    let steps: [OracleStep]
    let latency: LatencyProfile
    private let rng: Mutex<SplitMix64>

    public init(sim: SimDesktop, scenario: SimScenario, latency: LatencyProfile = LatencyProfile(medianMs: 2500, sigma: 0.25, seed: 5)) {
        self.sim = sim
        self.steps = scenario.oracle
        self.latency = latency
        self.rng = Mutex(SplitMix64(seed: latency.seed))
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.structuredOutput = true
        return ModelDescriptor(provider: "oracle", model: "oracle-planner", capabilities: c, pricing: nil, imageLimits: .generic,
                               isLocal: true, notes: "ORACLE mock for harness ablations; synthetic latency")
    }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        let ms = rng.withLock { latency.sample(&$0) }
        try await simulatedDelay(ms: ms)
        var out: [JSONValue] = []
        for s in steps {
            let instr: String
            switch s {
            case .press(let k): instr = "click \(await sim.title(ofKey: k) ?? k)"
            case .setValue(let k, let v): instr = "set \(await sim.title(ofKey: k) ?? k) to \"\(v)\""
            case .typeInto(let k, let v): instr = "type \"\(v)\" into \(await sim.title(ofKey: k) ?? k)"
            case .key(let c): instr = "press \(c)"
            case .open(let a): instr = "open \(a)"
            case .scroll(let n): instr = "scroll down \(n)"
            case .drag(let a, let b): instr = "drag \(await sim.title(ofKey: a) ?? a) onto \(await sim.title(ofKey: b) ?? b)"
            }
            out.append(["instruction": .string(instr), "success": ""])
        }
        let v: JSONValue = ["steps": .array(out)]
        return StructuredResponse(value: v, rawText: v.compactString(),
                                  usage: ModelUsage(inputTokens: (request.messages.last?.text.count ?? 0) / 4, outputTokens: 20 * out.count),
                                  latency: ModelLatency(totalMs: ms, firstTokenMs: ms * 0.5))
    }
}

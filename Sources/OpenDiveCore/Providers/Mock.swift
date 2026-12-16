import Foundation

/// Synthetic latency profile for *explicitly simulated* models. Used only by tests and by
/// offline ablation runs, which label their results as simulated.
public struct LatencyProfile: Codable, Sendable, Hashable {
    public var medianMs: Double
    /// Log-normal sigma; 0 = fixed latency.
    public var sigma: Double
    public var seed: UInt64

    public init(medianMs: Double, sigma: Double = 0, seed: UInt64 = 7) {
        self.medianMs = medianMs
        self.sigma = sigma
        self.seed = seed
    }

    public static let instant = LatencyProfile(medianMs: 0)

    func sample(_ rng: inout SplitMix64) -> Double {
        guard sigma > 0 else { return medianMs }
        return medianMs * exp(sigma * rng.nextNormal())
    }
}

/// Sleeps with cooperative cancellation (a cancelled task stops waiting immediately).
func simulatedDelay(ms: Double) async throws {
    guard ms > 0 else { try Task.checkCancellation(); return }
    try await Task.sleep(nanoseconds: UInt64(ms * 1_000_000))
}

/// MOCK. Structured model driven by a deterministic handler. Never presented as a real provider.
public final class ScriptedStructuredModel: StructuredModel, @unchecked Sendable {
    public typealias Handler = @Sendable (StructuredRequest, Int) throws -> JSONValue
    let handler: Handler
    let latency: LatencyProfile
    let name: String
    let costPerCall: Double
    private let lock = NSLock()
    private var rng: SplitMix64
    private var calls = 0

    public init(name: String = "mock-structured", latency: LatencyProfile = .instant, costPerCallUSD: Double = 0,
                handler: @escaping Handler) {
        self.name = name
        self.handler = handler
        self.latency = latency
        self.costPerCall = costPerCallUSD
        self.rng = SplitMix64(seed: latency.seed)
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.structuredOutput = true; c.localExecution = true; c.usageReporting = true
        return ModelDescriptor(provider: "mock", model: name, capabilities: c, pricing: nil, imageLimits: .generic, isLocal: true,
                               notes: "deterministic mock for tests/simulation")
    }

    public var callCount: Int { lock.withLock { calls } }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        let (ms, n) = lock.withLock { () -> (Double, Int) in
            calls += 1
            return (latency.sample(&rng), calls)
        }
        try await simulatedDelay(ms: ms)
        let v = try handler(request, n)
        return StructuredResponse(value: v, rawText: v.compactString(),
                                  usage: ModelUsage(inputTokens: request.messages.map(\.text.count).reduce(0, +) / 4,
                                                    outputTokens: 50, costUSD: costPerCall),
                                  latency: ModelLatency(totalMs: ms))
    }
}

/// MOCK. Computer-use model driven by a deterministic handler that receives the turn index and the
/// previous results. Used to test the orchestration of native computer-use providers and to run
/// oracle-policy harness ablations in the simulator.
public final class ScriptedComputerUseModel: ComputerUseModel, @unchecked Sendable {
    public typealias Handler = @Sendable (_ turn: Int, _ results: [ComputerCallResult], _ corrections: [String]) -> ComputerTurn
    let handler: Handler
    let latency: LatencyProfile
    let name: String

    public init(name: String = "mock-computer-use", latency: LatencyProfile = .instant, handler: @escaping Handler) {
        self.name = name
        self.handler = handler
        self.latency = latency
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = true; c.nativeComputerUse = true; c.actionBatching = true; c.localExecution = true
        return ModelDescriptor(provider: "mock", model: name, capabilities: c, pricing: nil, imageLimits: .claudeHighRes, isLocal: true,
                               notes: "deterministic mock")
    }

    public func makeSession(system: String) -> any ComputerUseSession {
        ScriptedComputerUseSession(handler: handler, latency: latency)
    }
}

final class ScriptedComputerUseSession: ComputerUseSession, @unchecked Sendable {
    let handler: ScriptedComputerUseModel.Handler
    let latency: LatencyProfile
    private let lock = NSLock()
    private var turn = 0
    private var rng: SplitMix64

    init(handler: @escaping ScriptedComputerUseModel.Handler, latency: LatencyProfile) {
        self.handler = handler
        self.latency = latency
        self.rng = SplitMix64(seed: latency.seed)
    }

    private func run(_ results: [ComputerCallResult], _ corrections: [String]) async throws -> ComputerTurn {
        let (t, ms) = lock.withLock { () -> (Int, Double) in
            defer { turn += 1 }
            return (turn, latency.sample(&rng))
        }
        try await simulatedDelay(ms: ms)
        var out = handler(t, results, corrections)
        out.latency = ModelLatency(totalMs: ms, firstTokenMs: ms * 0.6, firstActionMs: ms * 0.8)
        return out
    }

    func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn {
        try await run([], [])
    }

    func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn {
        try await run(results, corrections)
    }
}

/// Test transport replaying canned HTTP responses (wire-format tests without credentials).
public final class ReplayTransport: HTTPTransport, @unchecked Sendable {
    public struct Canned: Sendable {
        public var status: Int
        public var body: String
        public var headers: [String: String]
        public init(status: Int = 200, body: String, headers: [String: String] = [:]) {
            self.status = status
            self.body = body
            self.headers = headers
        }
    }

    private let lock = NSLock()
    private var queue: [Canned]
    public private(set) var requests: [URLRequest] = []

    public init(_ responses: [Canned]) { queue = responses }

    public var recordedBodies: [JSONValue] {
        lock.withLock { requests.compactMap { $0.httpBody.flatMap { try? JSONValue.parse($0) } } }
    }

    private func pop(_ r: URLRequest) throws -> Canned {
        try lock.withLock {
            requests.append(r)
            guard !queue.isEmpty else { throw ProviderError.invalidResponse("replay transport exhausted") }
            return queue.removeFirst()
        }
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse, HTTPTiming) {
        let c = try pop(request)
        let resp = HTTPURLResponse(url: request.url!, statusCode: c.status, httpVersion: "HTTP/1.1", headerFields: c.headers)!
        return (Data(c.body.utf8), resp, HTTPTiming(firstByteMs: 0, totalMs: 0))
    }

    public func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let c = try pop(request)
        let resp = HTTPURLResponse(url: request.url!, statusCode: c.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        // Mirror URLSession's AsyncLineSequence, which drops empty lines.
        let ls = c.body.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return (resp, AsyncThrowingStream { cont in
            for l in ls { cont.yield(l) }
            cont.finish()
        })
    }
}

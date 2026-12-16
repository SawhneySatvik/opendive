import Foundation
import Synchronization

public struct SpendLimits: Codable, Sendable, Hashable {
    public var perTaskUSD: Double
    public var dailyUSD: Double
    public var monthlyUSD: Double
    public var unknownPriceEstimateUSD: Double
    public init(perTaskUSD: Double = 0.5, dailyUSD: Double = 5, monthlyUSD: Double = 50, unknownPriceEstimateUSD: Double = 0.02) {
        self.perTaskUSD = perTaskUSD
        self.dailyUSD = dailyUSD
        self.monthlyUSD = monthlyUSD
        self.unknownPriceEstimateUSD = unknownPriceEstimateUSD
    }
}

/// Persistent spend accounting with hard limits checked *before* every remote model call.
/// Local models are never charged or blocked.
public final class SpendLedger: Sendable {
    public struct Snapshot: Codable, Sendable, Hashable {
        public var day: String
        public var dayUSD: Double
        public var month: String
        public var monthUSD: Double
        public var taskUSD: Double
        public var estimatedCalls: Int
        public var limits: SpendLimits
    }

    struct Persisted: Codable { var day: String; var dayUSD: Double; var month: String; var monthUSD: Double }

    private struct State {
        var p: Persisted
        var taskUSD = 0.0
        var estimatedCalls = 0
        var limits: SpendLimits
    }

    private let state: Mutex<State>
    private let url: URL?

    public init(limits: SpendLimits, url: URL? = nil) {
        self.url = url
        var p = Persisted(day: "", dayUSD: 0, month: "", monthUSD: 0)
        if let url, let d = try? Data(contentsOf: url), let x = try? JSONDecoder().decode(Persisted.self, from: d) { p = x }
        state = Mutex(State(p: p, limits: limits))
        state.withLock { Self.roll(&$0.p) }
    }

    public static func inMemory(_ limits: SpendLimits = SpendLimits()) -> SpendLedger { SpendLedger(limits: limits) }

    static func roll(_ p: inout Persisted, now: Date = Date()) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: now)
        let month = String(day.prefix(7))
        if p.day != day { p.day = day; p.dayUSD = 0 }
        if p.month != month { p.month = month; p.monthUSD = 0 }
    }

    public func setLimits(_ l: SpendLimits) { state.withLock { $0.limits = l } }

    public func beginTask() { state.withLock { $0.taskUSD = 0; $0.estimatedCalls = 0 } }

    public var snapshot: Snapshot {
        state.withLock { s in
            Self.roll(&s.p)
            return Snapshot(day: s.p.day, dayUSD: s.p.dayUSD, month: s.p.month, monthUSD: s.p.monthUSD, taskUSD: s.taskUSD,
                            estimatedCalls: s.estimatedCalls, limits: s.limits)
        }
    }

    /// Throws `ProviderError.budgetExceeded` when a remote call would start past any limit.
    public func authorize(isLocal: Bool) throws {
        guard !isLocal else { return }
        try state.withLock { s in
            Self.roll(&s.p)
            if s.taskUSD >= s.limits.perTaskUSD || s.p.dayUSD >= s.limits.dailyUSD || s.p.monthUSD >= s.limits.monthlyUSD {
                throw ProviderError.budgetExceeded
            }
        }
    }

    /// Records the actual cost of a finished call (or the conservative estimate when unknown).
    public func record(costUSD: Double?, isLocal: Bool) {
        guard !isLocal else { return }
        let p = state.withLock { s -> Persisted in
            Self.roll(&s.p)
            let c: Double
            if let costUSD { c = costUSD } else { c = s.limits.unknownPriceEstimateUSD; s.estimatedCalls += 1 }
            s.taskUSD += c
            s.p.dayUSD += c
            s.p.monthUSD += c
            return s.p
        }
        if let url, let d = try? JSONEncoder().encode(p) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? d.write(to: url, options: .atomic)
        }
    }
}

/// Enforces the spend ledger around any structured model.
public struct GuardedStructuredModel: StructuredModel {
    public let inner: any StructuredModel
    let ledger: SpendLedger
    public init(_ inner: any StructuredModel, ledger: SpendLedger) { self.inner = inner; self.ledger = ledger }
    public var descriptor: ModelDescriptor { inner.descriptor }
    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        let local = inner.descriptor.isLocal
        try ledger.authorize(isLocal: local)
        let r = try await inner.generate(request)
        ledger.record(costUSD: r.usage.costUSD, isLocal: local)
        return r
    }
}

/// Enforces the spend ledger around every turn of a computer-use session.
public struct GuardedComputerUseModel: ComputerUseModel {
    public let inner: any ComputerUseModel
    let ledger: SpendLedger
    public init(_ inner: any ComputerUseModel, ledger: SpendLedger) { self.inner = inner; self.ledger = ledger }
    public var descriptor: ModelDescriptor { inner.descriptor }
    public func makeSession(system: String) -> any ComputerUseSession {
        GuardedSession(inner: inner.makeSession(system: system), ledger: ledger, isLocal: inner.descriptor.isLocal)
    }

    final class GuardedSession: ComputerUseSession, @unchecked Sendable {
        let inner: any ComputerUseSession
        let ledger: SpendLedger
        let isLocal: Bool
        init(inner: any ComputerUseSession, ledger: SpendLedger, isLocal: Bool) { self.inner = inner; self.ledger = ledger; self.isLocal = isLocal }

        func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn {
            try ledger.authorize(isLocal: isLocal)
            let t = try await inner.start(task: task, screenshot: screenshot, context: context)
            ledger.record(costUSD: t.usage.costUSD, isLocal: isLocal)
            return t
        }

        func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn {
            try ledger.authorize(isLocal: isLocal)
            let t = try await inner.next(results: results, corrections: corrections, acknowledgedSafetyChecks: acknowledgedSafetyChecks)
            ledger.record(costUSD: t.usage.costUSD, isLocal: isLocal)
            return t
        }
    }
}

/// Lists models on an endpoint and probes their capabilities. Read-only; never pulls weights.
public enum ModelDiscovery {
    public struct Found: Sendable, Hashable, Codable {
        public var id: String
        public var vision: Bool?
        public var sizeBytes: Int64?
    }

    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && !SecretHeuristics.containsSecret(id) &&
            !id.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }
    }

    private static func ids(_ data: Data, _ response: HTTPURLResponse, key: String?) throws -> [String] {
        guard (200..<300).contains(response.statusCode) else {
            // Some servers echo credentials or request data in their error bodies.
            throw ProviderError.http(status: response.statusCode, body: "Could not fetch the model list")
        }
        guard let rows = try JSONValue.parse(data)["data"]?.arrayValue else {
            throw ProviderError.invalidResponse("Expected a model list")
        }
        let ids = rows.compactMap { $0["id"]?.stringValue }.filter { id in
            validID(id) && !(key.map { $0.count >= 8 && id.contains($0) } ?? false)
        }
        return Set(ids).sorted()
    }

    public static func list(_ e: ProviderEntry, credentials: any CredentialStore, privacy: PrivacySettings = .init(),
                            transport: any HTTPTransport = URLSessionTransport()) async throws -> [Found] {
        guard e.enabled else { throw ProviderError.unsupported("Enable the provider first") }
        if let issue = e.connectionIssue(privacy) { throw ProviderError.unsupported(issue) }
        switch e.kind {
        case .appleOnDevice:
            return [Found(id: "system", vision: false)]
        case .anthropic:
            guard let key = e.credentialKey.flatMap(credentials.apiKey(for:)) else { throw ProviderError.missingCredentials(e.name) }
            guard let base = URL(string: e.baseURL) else { throw ProviderError.unsupported("bad URL") }
            var r = URLRequest(url: base.appendingPathComponent("v1/models"), timeoutInterval: 10)
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue(AnthropicConfig().apiVersion, forHTTPHeaderField: "anthropic-version")
            let (d, resp, _) = try await transport.send(r)
            return try ids(d, resp, key: key).map { Found(id: $0, vision: true) }
        case .openai, .openaiCompatible:
            guard let base = URL(string: e.baseURL) else { throw ProviderError.unsupported("bad URL") }
            var r = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: e.isLocal ? 3 : 10)
            let credential = e.credentialKey.flatMap(credentials.apiKey(for:))
            if e.needsKey {
                guard let key = credential else { throw ProviderError.missingCredentials(e.name) }
                r.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
            }
            let (d, resp, _) = try await transport.send(r)
            var found = try ids(d, resp, key: credential)
                .map { Found(id: $0, vision: e.visionModels.contains($0) ? true : nil) }
            // Ollama reports capabilities (e.g. "vision") from /api/show.
            if e.isLocal, let root = ollamaRoot(base) {
                for i in found.indices {
                    try Task.checkCancellation()
                    var s = URLRequest(url: root.appendingPathComponent("api/show"), timeoutInterval: 3)
                    s.httpMethod = "POST"
                    s.setValue("application/json", forHTTPHeaderField: "content-type")
                    s.httpBody = try? JSONValue.object(["model": .string(found[i].id)]).serialized()
                    if let (sd, sr, _) = try? await transport.send(s), sr.statusCode == 200, let v = try? JSONValue.parse(sd) {
                        if let caps = v["capabilities"]?.arrayValue?.compactMap(\.stringValue) { found[i].vision = caps.contains("vision") }
                    }
                }
            }
            return found
        }
    }

    static func ollamaRoot(_ base: URL) -> URL? {
        guard base.port == 11434 else { return nil }
        return base.deletingLastPathComponent()
    }

    /// One tiny structured request to verify credentials, model id and JSON support.
    /// Costs a few dozen tokens on paid providers; run only on explicit user action.
    public static func smokeTest(_ model: any StructuredModel) async -> (ok: Bool, latencyMs: Double, detail: String) {
        let req = StructuredRequest(system: "Reply with JSON only.", messages: [ChatMessage(role: .user, text: "Return {\"ok\": true}.")],
                                    schemaName: "ping", schema: ["type": "object", "additionalProperties": false, "required": ["ok"],
                                                                 "properties": ["ok": ["type": "boolean"]]], maxTokens: 64)
        let clock = SystemMonotonicClock()
        let t0 = clock.nowNs()
        do {
            let r = try await model.generate(req)
            return (r.value["ok"]?.boolValue == true, clock.nowNs().msSince(t0), r.value["ok"]?.boolValue == true ? "ok" : "unexpected reply")
        } catch {
            return (false, clock.nowNs().msSince(t0), "Check the endpoint, model ID, key and budget.")
        }
    }
}

import Foundation
import CoreGraphics

/// OpenAI Responses API with the `computer` tool. Field names follow the official guide
/// (developers.openai.com, read 2026-12-16): `computer_call` with an ordered `actions` array and
/// `computer_call_output` carrying a `computer_screenshot`. Shapes for `scroll`, `keypress` and
/// `drag` are not spelled out on that page and follow the earlier published schema
/// (`scroll_x/scroll_y`, `keys`, `path`); they are UNVERIFIED against the live API.
public struct OpenAIConfig: Codable, Sendable, Hashable {
    /// The computer-tool examples in the guide use `gpt-6.2-sol` (configurable; not asserted to be "latest").
    public var model: String = "gpt-6.2-sol"
    public var baseURL: URL = URL(string: "https://api.openai.com/v1")!
    public var reasoningEffort: String? = "low"
    /// `store: false` keeps conversation state client-side (privacy); history is replayed.
    public var store: Bool = false
    public var timeoutSeconds: Double = 120
    public var pricing: Pricing?
    public init() {}
}

enum OpenAIWire {
    static func action(_ a: JSONValue) -> ComputerAction {
        func p(_ x: JSONValue?, _ y: JSONValue?) -> CGPoint? {
            guard let x = x?.doubleValue, let y = y?.doubleValue else { return nil }
            return CGPoint(x: x, y: y)
        }
        switch a["type"]?.stringValue ?? "" {
        case "screenshot": return .screenshot
        case "click":
            let b: MouseButton = switch a["button"]?.stringValue ?? "left" {
            case "right": .right
            case "wheel", "middle": .middle
            default: .left
            }
            return .click(at: p(a["x"], a["y"]), button: b, count: 1, modifiers: [])
        case "double_click": return .click(at: p(a["x"], a["y"]), button: .left, count: 2, modifiers: [])
        case "move": return p(a["x"], a["y"]).map { .move(to: $0) } ?? .unsupported(name: "move")
        case "drag":
            let path = (a["path"]?.arrayValue ?? []).compactMap { p($0["x"], $0["y"]) }
            return path.count >= 2 ? .drag(path: path, modifiers: []) : .unsupported(name: "drag(path)")
        case "scroll":
            // scroll_x / scroll_y are pixel deltas; convert to wheel clicks (≈ 40 px per click).
            let sx = a["scroll_x"]?.doubleValue ?? 0, sy = a["scroll_y"]?.doubleValue ?? 0
            func clicks(_ v: Double) -> Int { v == 0 ? 0 : (v > 0 ? max(1, Int(v / 40)) : min(-1, Int(v / 40))) }
            return .scroll(at: p(a["x"], a["y"]), dx: clicks(sx), dy: clicks(sy), modifiers: [])
        case "type": return .type(a["text"]?.stringValue ?? "")
        case "keypress":
            let keys = (a["keys"]?.arrayValue ?? []).compactMap(\.stringValue)
            guard let combo = KeyCombo.parse(keys.joined(separator: "+")) else { return .unsupported(name: "keypress") }
            return .key(combo, repeatCount: 1)
        case "wait": return .wait(seconds: 1)
        default: return .unsupported(name: a["type"]?.stringValue ?? "?")
        }
    }
}

public final class OpenAIComputerUseSession: ComputerUseSession, @unchecked Sendable {
    let config: OpenAIConfig
    let apiKey: String
    let transport: any HTTPTransport
    let system: String
    let clock = SystemMonotonicClock()
    private let lock = NSLock()
    private var items: [JSONValue] = []
    private var pendingCalls: [(callID: String, actionCount: Int, safety: [JSONValue])] = []

    init(config: OpenAIConfig, apiKey: String, transport: any HTTPTransport, system: String) {
        self.config = config
        self.apiKey = apiKey
        self.transport = transport
        self.system = system
    }

    func shot(_ img: EncodedImage) -> JSONValue {
        ["type": "computer_screenshot", "image_url": .string("data:\(img.mediaType);base64,\(img.base64)"), "detail": "original"]
    }

    public func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn {
        lock.withLock {
            items = [["role": "user", "content": [
                ["type": "input_text", "text": .string("\(task)\n\n\(context)")],
                ["type": "input_image", "image_url": .string("data:\(screenshot.mediaType);base64,\(screenshot.base64)"), "detail": "original"],
            ]]]
        }
        return try await send()
    }

    public func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn {
        let pending = lock.withLock { pendingCalls }
        // One computer_call_output per computer_call; the latest screenshot among its results.
        for call in pending {
            let rs = results.filter { $0.callID.hasPrefix(call.callID) }
            guard let img = rs.compactMap(\.image).last else {
                throw ProviderError.unsupported("computer_call_output requires a screenshot")
            }
            var out: [String: JSONValue] = ["type": "computer_call_output", "call_id": .string(call.callID), "output": shot(img)]
            let acked = call.safety.filter { acknowledgedSafetyChecks.contains($0["id"]?.stringValue ?? "") }
            if !acked.isEmpty { out["acknowledged_safety_checks"] = .array(acked) }
            lock.withLock { items.append(.object(out)) }
        }
        for c in corrections {
            lock.withLock { items.append(["role": "user", "content": [["type": "input_text", "text": .string("User correction: \(c)")]]]) }
        }
        return try await send()
    }

    private func send() async throws -> ComputerTurn {
        var body: [String: JSONValue] = [
            "model": .string(config.model), "instructions": .string(system), "tools": [["type": "computer"]],
            "input": .array(lock.withLock { items }), "store": .bool(config.store),
            "include": ["reasoning.encrypted_content"],
        ]
        if let e = config.reasoningEffort { body["reasoning"] = ["effort": .string(e)] }
        let req = try HTTPSupport.jsonRequest(url: config.baseURL.appendingPathComponent("responses"),
                                              headers: ["authorization": "Bearer \(apiKey)"], body: .object(body),
                                              timeout: config.timeoutSeconds)
        let t0 = clock.nowNs()
        let (data, resp, _) = try await transport.send(req)
        try HTTPSupport.ensureOK(resp, data)
        let v = try JSONValue.parse(data)
        let output = v["output"]?.arrayValue ?? []
        var calls: [ComputerCall] = []
        var texts: [String] = []
        var pending: [(String, Int, [JSONValue])] = []
        var safety: [String] = []
        for item in output {
            lock.withLock { items.append(item) }
            switch item["type"]?.stringValue {
            case "computer_call":
                let cid = item["call_id"]?.stringValue ?? UUID().uuidString
                let acts = item["actions"]?.arrayValue ?? (item["action"].map { [$0] } ?? [])
                for (i, a) in acts.enumerated() { calls.append(ComputerCall(id: "\(cid)#\(i)", action: OpenAIWire.action(a))) }
                let checks = item["pending_safety_checks"]?.arrayValue ?? []
                safety += checks.compactMap { $0["id"]?.stringValue }
                pending.append((cid, acts.count, checks))
            case "message":
                for c in item["content"]?.arrayValue ?? [] { if let t = c["text"]?.stringValue { texts.append(t) } }
            default: break
            }
        }
        lock.withLock { pendingCalls = pending.map { ($0.0, $0.1, $0.2) } }
        var u = ModelUsage(inputTokens: v["usage"]?["input_tokens"]?.intValue ?? 0,
                           outputTokens: v["usage"]?["output_tokens"]?.intValue ?? 0,
                           cacheReadTokens: v["usage"]?["input_tokens_details"]?["cached_tokens"]?.intValue ?? 0)
        u.costUSD = config.pricing?.cost(u)
        return ComputerTurn(calls: calls, text: texts.joined(separator: "\n"), finished: calls.isEmpty,
                            stopReason: v["status"]?.stringValue, usage: u,
                            latency: ModelLatency(totalMs: clock.nowNs().msSince(t0)), pendingSafetyChecks: safety)
    }
}

public struct OpenAIComputerUseModel: ComputerUseModel {
    public let config: OpenAIConfig
    let credentials: any CredentialStore
    let transport: any HTTPTransport

    public init(config: OpenAIConfig, credentials: any CredentialStore, transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = true; c.toolCalling = true; c.nativeComputerUse = true; c.actionBatching = true
        c.usageReporting = true; c.sessionPersistence = config.store; c.structuredOutput = true
        return ModelDescriptor(provider: "openai", model: config.model, capabilities: c, pricing: config.pricing,
                               imageLimits: .generic, isLocal: false, notes: "Responses API computer tool; partially unverified wire shapes")
    }

    public func makeSession(system: String) -> any ComputerUseSession {
        OpenAIComputerUseSession(config: config, apiKey: credentials.apiKey(for: "openai") ?? "", transport: transport, system: system)
    }
}

/// Any `/chat/completions`-compatible endpoint (Ollama, llama.cpp `llama-server`, LM Studio, vLLM,
/// OpenRouter, Gemini's OpenAI-compatible endpoint) used as a structured-output model.
public struct OpenAICompatibleConfig: Codable, Sendable, Hashable {
    public var providerName: String = "ollama"
    public var model: String = "qwen3:0.6b"
    public var baseURL: URL = URL(string: "http://127.0.0.1:11434/v1")!
    /// Credential-store key, or nil for local servers.
    public var credentialKey: String?
    public var isLocal: Bool = true
    public var supportsImages: Bool = false
    /// Use `response_format: json_schema` (true) or `json_object` + schema in the prompt (false).
    public var jsonSchemaResponseFormat: Bool = true
    /// Extra top-level request fields (e.g. `{"reasoning_effort": "none"}`).
    public var extraBody: [String: JSONValue] = [:]
    /// Appended to the system prompt (e.g. `/no_think` for Qwen3 hybrid-thinking models).
    public var systemSuffix: String = ""
    public var timeoutSeconds: Double = 60
    public var pricing: Pricing?
    /// `max_tokens` for most servers; OpenAI's current models accept only `max_completion_tokens`.
    public var maxTokensField: String = "max_tokens"
    /// Attempts for rate-limited or overloaded responses (429, 502, 503), including the first.
    public var retryAttempts: Int = 4
    public var retryMaxWaitSeconds: Double = 30
    public init() {}
}

public struct OpenAICompatibleModel: StructuredModel {
    public let config: OpenAICompatibleConfig
    let credentials: any CredentialStore
    let transport: any HTTPTransport
    let clock = SystemMonotonicClock()

    public init(config: OpenAICompatibleConfig, credentials: any CredentialStore = StaticCredentialStore([:]),
                transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = config.supportsImages; c.structuredOutput = true; c.usageReporting = true; c.localExecution = config.isLocal
        return ModelDescriptor(provider: config.providerName, model: config.model, capabilities: c, pricing: config.pricing,
                               imageLimits: .generic, isLocal: config.isLocal)
    }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        var headers: [String: String] = [:]
        if let k = config.credentialKey {
            guard let key = credentials.apiKey(for: k) else { throw ProviderError.missingCredentials(k) }
            headers["authorization"] = "Bearer \(key)"
        }
        var sys = request.system + config.systemSuffix
        if !config.jsonSchemaResponseFormat { sys += "\n\nRespond with ONLY a JSON object matching this schema:\n\(request.schema.compactString())" }
        var msgs: [JSONValue] = [["role": "system", "content": .string(sys)]]
        for m in request.messages {
            if m.images.isEmpty || !config.supportsImages {
                msgs.append(["role": .string(m.role.rawValue), "content": .string(m.text)])
            } else {
                var parts: [JSONValue] = [["type": "text", "text": .string(m.text)]]
                for img in m.images {
                    parts.append(["type": "image_url", "image_url": ["url": .string("data:\(img.mediaType);base64,\(img.base64)")]])
                }
                msgs.append(["role": .string(m.role.rawValue), "content": .array(parts)])
            }
        }
        var body: [String: JSONValue] = ["model": .string(config.model), "messages": .array(msgs),
                                         config.maxTokensField: .number(Double(request.maxTokens)), "stream": false]
        body["response_format"] = config.jsonSchemaResponseFormat
            ? ["type": "json_schema", "json_schema": ["name": .string(request.schemaName), "schema": request.schema, "strict": true]]
            : ["type": "json_object"]
        for (k, v) in config.extraBody { body[k] = v }
        let req = try HTTPSupport.jsonRequest(url: config.baseURL.appendingPathComponent("chat/completions"), headers: headers,
                                              body: .object(body), timeout: request.interactiveFallback ? min(20, config.timeoutSeconds) : config.timeoutSeconds)
        let t0 = clock.nowNs()
        let attempts = request.interactiveFallback ? 1 : config.retryAttempts
        let (data, resp, _) = try await HTTPSupport.sendRetrying(transport, req, attempts: attempts,
                                                                 maxWaitSeconds: config.retryMaxWaitSeconds)
        try HTTPSupport.ensureOK(resp, data)
        let v = try JSONValue.parse(data)
        let text = v["choices"]?[0]?["message"]?["content"]?.stringValue ?? ""
        guard let obj = JSONValue.extractObject(from: text) else {
            throw ProviderError.invalidResponse("no JSON object in completion: \(text.prefix(200))")
        }
        var u = ModelUsage(inputTokens: v["usage"]?["prompt_tokens"]?.intValue ?? 0,
                           outputTokens: v["usage"]?["completion_tokens"]?.intValue ?? 0)
        u.costUSD = config.isLocal ? 0 : config.pricing?.cost(u)
        return StructuredResponse(value: obj, rawText: text, usage: u, latency: ModelLatency(totalMs: clock.nowNs().msSince(t0)))
    }

    /// Lightweight reachability probe (GET /models).
    public func isReachable() async -> Bool {
        var r = URLRequest(url: config.baseURL.appendingPathComponent("models"), timeoutInterval: 2)
        r.httpMethod = "GET"
        guard let (_, resp, _) = try? await transport.send(r) else { return false }
        return (200..<300).contains(resp.statusCode)
    }
}

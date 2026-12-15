import Foundation
import CoreGraphics
import Synchronization

/// Configuration for Claude via the Messages API (raw HTTP — there is no official Swift SDK).
public struct AnthropicConfig: Codable, Sendable, Hashable {
    public var model: String = "claude-opus-5-5"
    public var baseURL: URL = URL(string: "https://api.anthropic.com")!
    public var apiVersion: String = "2026-10-21"
    public var maxTokens: Int = 8192
    /// `output_config.effort` (`low`…`max`). Set explicitly: defaults differ by model
    /// (`medium` on Opus 5.5 / Haiku 5.5, `high` elsewhere). nil omits the field.
    public var effort: String? = "medium"
    /// `speed: "fast"` (fast mode; Opus 5.5 and Fable 5.2 on the Claude API; premium pricing).
    public var fastMode: Bool = false
    /// Server-side refusal fallbacks (`fallbacks: "default"`, beta `server-side-fallback-2026-07-01`).
    public var refusalFallbacks: Bool = true
    /// Top-level automatic prompt caching.
    public var promptCaching: Bool = true
    /// Disable the `zoom` member when the environment cannot produce zoom images.
    public var enableZoom: Bool = true
    public var timeoutSeconds: Double = 120

    public init() {}

    /// Models documented as rejecting refusal fallbacks (Haiku 5.5 has no server-side fallback).
    var fallbacksSupported: Bool { !model.hasPrefix("claude-haiku") }
}

enum AnthropicWire {
    static func headers(apiKey: String, config: AnthropicConfig, betas: [String]) -> [String: String] {
        var h = ["x-api-key": apiKey, "anthropic-version": config.apiVersion]
        if !betas.isEmpty { h["anthropic-beta"] = betas.joined(separator: ",") }
        return h
    }

    static func imageBlock(_ img: EncodedImage) -> JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": .string(img.mediaType), "data": .string(img.base64)]]
    }

    static func applyCommon(_ body: inout [String: JSONValue], config: AnthropicConfig) -> [String] {
        var betas: [String] = []
        if let e = config.effort { body["output_config"] = ["effort": .string(e)] }
        if config.fastMode { body["speed"] = "fast" }
        if config.refusalFallbacks && config.fallbacksSupported {
            body["fallbacks"] = "default"
            betas.append("server-side-fallback-2026-07-01")
        }
        if config.promptCaching { body["cache_control"] = ["type": "ephemeral"] }
        return betas
    }

    static func usage(from u: JSONValue?, pricing: Pricing?) -> ModelUsage {
        var m = ModelUsage(inputTokens: u?["input_tokens"]?.intValue ?? 0, outputTokens: u?["output_tokens"]?.intValue ?? 0,
                           cacheReadTokens: u?["cache_read_input_tokens"]?.intValue ?? 0,
                           cacheWriteTokens: u?["cache_creation_input_tokens"]?.intValue ?? 0)
        m.costUSD = pricing?.cost(m)
        return m
    }

    /// Maps one `computer_toolset_20260801` member `tool_use` block to a normalized action.
    static func action(name: String, input: JSONValue) -> ComputerAction {
        func pt(_ v: JSONValue?) -> CGPoint? {
            guard let a = v?.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue else { return nil }
            return CGPoint(x: x, y: y)
        }
        func mods(_ v: JSONValue?) -> [KeyModifier] {
            (v?.stringValue ?? "").split(separator: "+").compactMap { KeyModifier.parse(String($0)) }
        }
        switch name {
        case "screenshot": return .screenshot
        case "zoom":
            if let r = input["region"]?.arrayValue, r.count == 4, let x0 = r[0].doubleValue, let y0 = r[1].doubleValue,
               let x1 = r[2].doubleValue, let y1 = r[3].doubleValue {
                return .zoom(region: CGRect(x: min(x0, x1), y: min(y0, y1), width: abs(x1 - x0), height: abs(y1 - y0)))
            }
            return .unsupported(name: "zoom(bad region)")
        case "left_click": return .click(at: pt(input["coordinate"]), button: .left, count: 1, modifiers: mods(input["text"]))
        case "right_click": return .click(at: pt(input["coordinate"]), button: .right, count: 1, modifiers: mods(input["text"]))
        case "middle_click": return .click(at: pt(input["coordinate"]), button: .middle, count: 1, modifiers: mods(input["text"]))
        case "double_click": return .click(at: pt(input["coordinate"]), button: .left, count: 2, modifiers: mods(input["text"]))
        case "triple_click": return .click(at: pt(input["coordinate"]), button: .left, count: 3, modifiers: mods(input["text"]))
        case "mouse_move": return pt(input["coordinate"]).map { .move(to: $0) } ?? .unsupported(name: "mouse_move(no coordinate)")
        case "left_click_drag":
            guard let a = pt(input["start_coordinate"]), let b = pt(input["coordinate"]) else { return .unsupported(name: "drag(bad coordinates)") }
            return .drag(path: [a, b], modifiers: mods(input["text"]))
        case "left_mouse_down": return .mouseDown
        case "left_mouse_up": return .mouseUp
        case "cursor_position": return .cursorPosition
        case "scroll":
            let amount = input["scroll_amount"]?.intValue ?? 3
            let (dx, dy): (Int, Int) = switch input["scroll_direction"]?.stringValue ?? "down" {
            case "up": (0, -amount)
            case "left": (-amount, 0)
            case "right": (amount, 0)
            default: (0, amount)
            }
            return .scroll(at: pt(input["coordinate"]), dx: dx, dy: dy, modifiers: mods(input["text"]))
        case "type": return .type(input["text"]?.stringValue ?? "")
        case "key":
            guard let combo = KeyCombo.parse(input["text"]?.stringValue ?? "") else { return .unsupported(name: "key(unparseable)") }
            return .key(combo, repeatCount: input["repeat"]?.intValue ?? 1)
        case "hold_key":
            guard let combo = KeyCombo.parse(input["text"]?.stringValue ?? "") else { return .unsupported(name: "hold_key(unparseable)") }
            return .holdKey(combo, seconds: input["duration"]?.doubleValue ?? 1)
        case "wait": return .wait(seconds: input["duration"]?.doubleValue ?? 1)
        default: return .unsupported(name: name)
        }
    }
}

/// Scoped to one inference, through the guarded session. Only completed tool
/// blocks may enter the orchestrator. No partial JSON is an executable action.
enum CompletedTool {
    @TaskLocal static var receive: (@Sendable (ComputerCall) async throws -> Void)?
}

/// Assembles a streamed Messages API response into content blocks (kept verbatim for replay).
struct AnthropicStreamAssembler {
    var blocks: [Int: [String: JSONValue]] = [:]
    var partialJSON: [Int: String] = [:]
    var stopReason: String?
    var usage: [String: JSONValue] = [:]
    var model: String?
    var firstTokenNs: UInt64?
    var firstActionNs: UInt64?
    var errorMessage: String?

    mutating func consume(_ e: SSEEvent, nowNs: UInt64) throws {
        guard let v = try? JSONValue.parse(e.data) else { return }
        let type = v["type"]?.stringValue ?? e.event ?? ""
        switch type {
        case "message_start":
            model = v["message"]?["model"]?.stringValue
            if let u = v["message"]?["usage"]?.objectValue { usage.merge(u) { _, b in b } }
        case "content_block_start":
            guard let i = v["index"]?.intValue, let b = v["content_block"]?.objectValue else { return }
            blocks[i] = b
        case "content_block_delta":
            guard let i = v["index"]?.intValue, let d = v["delta"] else { return }
            if firstTokenNs == nil { firstTokenNs = nowNs }
            var b = blocks[i] ?? [:]
            switch d["type"]?.stringValue {
            case "text_delta": b["text"] = .string((b["text"]?.stringValue ?? "") + (d["text"]?.stringValue ?? ""))
            case "thinking_delta": b["thinking"] = .string((b["thinking"]?.stringValue ?? "") + (d["thinking"]?.stringValue ?? ""))
            case "signature_delta": b["signature"] = .string((b["signature"]?.stringValue ?? "") + (d["signature"]?.stringValue ?? ""))
            case "input_json_delta": partialJSON[i, default: ""] += d["partial_json"]?.stringValue ?? ""
            default: break
            }
            blocks[i] = b
        case "content_block_stop":
            guard let i = v["index"]?.intValue else { return }
            if let pj = partialJSON[i] {
                blocks[i]?["input"] = pj.isEmpty ? .object([:]) : try JSONValue.parse(pj)
                partialJSON[i] = nil
            }
            if blocks[i]?["type"]?.stringValue == "tool_use", firstActionNs == nil { firstActionNs = nowNs }
        case "message_delta":
            if let s = v["delta"]?["stop_reason"]?.stringValue { stopReason = s }
            if let u = v["usage"]?.objectValue { usage.merge(u) { _, b in b } }
        case "error":
            errorMessage = v["error"]?["message"]?.stringValue ?? e.data
        default:
            break
        }
    }

    var content: [JSONValue] { blocks.keys.sorted().compactMap { blocks[$0].map(JSONValue.object) } }
}

/// One Claude computer-use conversation. History is append-only: assistant turns are replayed
/// verbatim (thinking blocks are bound to the conversation prefix), and the system prompt and
/// tool list never change within a session.
public final class AnthropicComputerUseSession: ComputerUseSession, @unchecked Sendable {
    private let config: AnthropicConfig
    private let apiKey: String
    private let transport: any HTTPTransport
    private let system: String
    private let pricing: Pricing?
    private let clock = SystemMonotonicClock()
    private let lock = NSLock()
    private var messages: [JSONValue] = []
    private var pendingToolUseIDs: [String] = []

    init(config: AnthropicConfig, apiKey: String, transport: any HTTPTransport, system: String, pricing: Pricing?) {
        self.config = config
        self.apiKey = apiKey
        self.transport = transport
        self.system = system
        self.pricing = pricing
    }

    public func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn {
        let text = "\(task)\n\n\(context)"
        lock.withLock { messages = [["role": "user", "content": [["type": "text", "text": .string(text)], AnthropicWire.imageBlock(screenshot)]]] }
        return try await send()
    }

    public func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn {
        var content: [JSONValue] = []
        let pending = lock.withLock { pendingToolUseIDs }
        let byID = Dictionary(results.map { ($0.callID, $0) }, uniquingKeysWith: { a, _ in a })
        for id in pending {
            let r = byID[id] ?? ComputerCallResult(callID: id, status: .notExecuted)
            var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(id), "toolset_name": "computer"]
            switch r.status {
            case .ok:
                var parts: [JSONValue] = []
                if let t = r.text { parts.append(["type": "text", "text": .string(t)]) }
                if let img = r.image { parts.append(AnthropicWire.imageBlock(img)) }
                if parts.isEmpty { parts.append(["type": "text", "text": "OK"]) }
                block["content"] = .array(parts)
            case .error(let msg):
                block["content"] = .string("Error: \(msg)")
                block["is_error"] = true
            case .notExecuted:
                block["content"] = "Not executed: an earlier computer action in this turn failed."
                block["is_error"] = true
            }
            content.append(.object(block))
        }
        for c in corrections {
            content.append(["type": "text", "text": .string("User correction (from the user, authoritative): \(c)")])
        }
        if content.isEmpty { content.append(["type": "text", "text": "Continue."]) }
        lock.withLock { messages.append(["role": "user", "content": .array(content)]) }
        return try await send()
    }

    private func send() async throws -> ComputerTurn {
        var tool: [String: JSONValue] = ["type": "computer_toolset_20260801"]
        if !config.enableZoom { tool["configs"] = ["zoom": ["enabled": false]] }
        var body: [String: JSONValue] = [
            "model": .string(config.model),
            "max_tokens": .number(Double(config.maxTokens)),
            "system": .string(system),
            "tools": [.object(tool)],
            "messages": .array(lock.withLock { messages }),
            "stream": true,
        ]
        let betas = AnthropicWire.applyCommon(&body, config: config)
        let req = try HTTPSupport.jsonRequest(url: config.baseURL.appendingPathComponent("v1/messages"),
                                              headers: AnthropicWire.headers(apiKey: apiKey, config: config, betas: betas),
                                              body: .object(body), timeout: config.timeoutSeconds)
        let t0 = clock.nowNs()
        let (resp, lines) = try await transport.lines(req)
        let firstByte = clock.nowNs().msSince(t0)
        var asm = AnthropicStreamAssembler()
        var dec = SSEDecoder()
        if !(200..<300).contains(resp.statusCode) {
            var bodyText = ""
            for try await l in lines { bodyText += l }
            throw ProviderError.http(status: resp.statusCode, body: bodyText)
        }
        var closed = Set<Int>()
        var delivered = Set<String>()
        for try await line in lines {
            try Task.checkCancellation()
            for ev in dec.feedCompact(line) {
                guard let v = try? JSONValue.parse(ev.data) else { throw ProviderError.invalidResponse("Invalid stream event") }
                let type = v["type"]?.stringValue ?? ev.event ?? ""
                if let i = v["index"]?.intValue, closed.contains(i) {
                    throw ProviderError.invalidResponse("A closed tool block changed")
                }
                try asm.consume(ev, nowNs: clock.nowNs())
                if asm.errorMessage != nil { throw ProviderError.invalidResponse("Provider ended the stream with an error") }
                guard type == "content_block_stop", let index = v["index"]?.intValue else { continue }
                closed.insert(index)
                guard let block = asm.blocks[index], block["type"]?.stringValue == "tool_use" else { continue }
                guard let id = block["id"]?.stringValue, !id.isEmpty, delivered.insert(id).inserted,
                      let name = block["name"]?.stringValue, let input = block["input"], input.objectValue != nil else {
                    throw ProviderError.invalidResponse("Incomplete or duplicate tool call")
                }
                let action = AnthropicWire.action(name: name, input: input)
                try await CompletedTool.receive?(ComputerCall(id: id, action: action))
            }
        }
        guard asm.blocks.keys.allSatisfy(closed.contains), asm.stopReason != nil else {
            throw ProviderError.invalidResponse("Incomplete computer-use stream")
        }
        if let ev = dec.flush() { try asm.consume(ev, nowNs: clock.nowNs()) }
        if let err = asm.errorMessage { throw ProviderError.invalidResponse(err) }
        let total = clock.nowNs().msSince(t0)
        let content = asm.content
        lock.withLock { messages.append(["role": "assistant", "content": .array(content)]) }

        var calls: [ComputerCall] = []
        var texts: [String] = []
        for b in content {
            switch b["type"]?.stringValue {
            case "tool_use":
                let id = b["id"]?.stringValue ?? UUID().uuidString
                let name = b["name"]?.stringValue ?? ""
                calls.append(ComputerCall(id: id, action: AnthropicWire.action(name: name, input: b["input"] ?? .object([:]))))
            case "text": if let t = b["text"]?.stringValue { texts.append(t) }
            case "thinking": if let t = b["thinking"]?.stringValue, !t.isEmpty { texts.append(t) }
            default: break
            }
        }
        lock.withLock { pendingToolUseIDs = calls.map(\.id) }
        if asm.stopReason == "refusal" { throw ProviderError.refusal(texts.joined(separator: " ")) }
        return ComputerTurn(calls: calls, text: texts.joined(separator: "\n"),
                            finished: calls.isEmpty && asm.stopReason != "pause_turn", stopReason: asm.stopReason,
                            usage: AnthropicWire.usage(from: .object(asm.usage), pricing: pricing),
                            latency: ModelLatency(totalMs: total, firstByteMs: firstByte,
                                                  firstTokenMs: asm.firstTokenNs.map { $0.msSince(t0) },
                                                  firstActionMs: asm.firstActionNs.map { $0.msSince(t0) }))
    }

    /// Request body for the next call (exposed for wire-format tests).
    func debugMessages() -> [JSONValue] { lock.withLock { messages } }
}

public struct AnthropicComputerUseModel: ComputerUseModel {
    public let config: AnthropicConfig
    let credentials: any CredentialStore
    let transport: any HTTPTransport

    public init(config: AnthropicConfig, credentials: any CredentialStore, transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = true; c.textStreaming = true; c.toolCalling = true; c.nativeComputerUse = true
        c.actionBatching = true; c.contextCaching = true; c.usageReporting = true; c.structuredOutput = true
        return ModelDescriptor(provider: "anthropic", model: config.model, capabilities: c, pricing: Pricing.anthropic[config.model],
                               imageLimits: .claudeHighRes, isLocal: false,
                               notes: "computer_toolset_20260801; screenshots must fit limits (rejected, not resized)")
    }

    public var isConfigured: Bool { credentials.apiKey(for: "anthropic") != nil }

    public func makeSession(system: String) -> any ComputerUseSession {
        AnthropicComputerUseSession(config: config, apiKey: credentials.apiKey(for: "anthropic") ?? "", transport: transport,
                                    system: system, pricing: Pricing.anthropic[config.model])
    }
}

/// Claude as a structured-output model: a strict custom tool the model is instructed to call
/// (forced `tool_choice` is rejected on Opus 5.5 / Sonnet 5.5, so `auto` + instruction is used).
public struct AnthropicStructuredModel: StructuredModel {
    public let config: AnthropicConfig
    let credentials: any CredentialStore
    let transport: any HTTPTransport
    let clock = SystemMonotonicClock()

    public init(config: AnthropicConfig, credentials: any CredentialStore, transport: any HTTPTransport = URLSessionTransport()) {
        self.config = config
        self.credentials = credentials
        self.transport = transport
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.visualInput = true; c.structuredOutput = true; c.toolCalling = true; c.contextCaching = true; c.usageReporting = true
        return ModelDescriptor(provider: "anthropic", model: config.model, capabilities: c, pricing: Pricing.anthropic[config.model],
                               imageLimits: .claudeHighRes, isLocal: false)
    }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        guard let key = credentials.apiKey(for: "anthropic") else { throw ProviderError.missingCredentials("anthropic") }
        let msgs: [JSONValue] = request.messages.map { m in
            var content: [JSONValue] = [["type": "text", "text": .string(m.text)]]
            content.append(contentsOf: m.images.map(AnthropicWire.imageBlock))
            return ["role": .string(m.role.rawValue), "content": .array(content)]
        }
        var body: [String: JSONValue] = [
            "model": .string(config.model), "max_tokens": .number(Double(max(request.maxTokens, 2048))),
            "system": .string(request.system + "\n\nAlways answer by calling the `\(request.schemaName)` tool exactly once."),
            "tools": [["name": .string(request.schemaName), "description": "Submit the structured answer.",
                       "input_schema": request.schema, "strict": true]],
            "tool_choice": ["type": "auto"],
            "messages": .array(msgs),
        ]
        let betas = AnthropicWire.applyCommon(&body, config: config)
        let req = try HTTPSupport.jsonRequest(url: config.baseURL.appendingPathComponent("v1/messages"),
                                              headers: AnthropicWire.headers(apiKey: key, config: config, betas: betas),
                                              body: .object(body), timeout: config.timeoutSeconds)
        let t0 = clock.nowNs()
        let (data, resp, _) = try await transport.send(req)
        try HTTPSupport.ensureOK(resp, data)
        let v = try JSONValue.parse(data)
        if v["stop_reason"]?.stringValue == "refusal" { throw ProviderError.refusal("structured request refused") }
        guard let tool = v["content"]?.arrayValue?.first(where: { $0["type"]?.stringValue == "tool_use" }),
              let input = tool["input"] else {
            throw ProviderError.invalidResponse("no \(request.schemaName) tool call in response")
        }
        return StructuredResponse(value: input, rawText: input.compactString(),
                                  usage: AnthropicWire.usage(from: v["usage"], pricing: Pricing.anthropic[config.model]),
                                  latency: ModelLatency(totalMs: clock.nowNs().msSince(t0)))
    }
}

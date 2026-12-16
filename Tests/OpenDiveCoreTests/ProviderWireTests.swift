import Testing
import Foundation
import CoreGraphics
@testable import OpenDiveCore

/// Wire-format tests against documented request/response shapes, using a replay transport
/// (no credentials, no network).
@Suite("Provider wire formats")
struct ProviderWireTests {
    static let sse = """
    event: message_start
    data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1800,"output_tokens":1,"cache_read_input_tokens":1200}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Opening the form."}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":0}

    event: content_block_start
    data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"toolu_1","name":"left_click","toolset_name":"computer","input":{}}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\\"coordinate\\": [640,"}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":" 400]}"}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":1}

    event: content_block_start
    data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_2","name":"type","toolset_name":"computer","input":{}}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"text\\": \\"hello\\"}"}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":2}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":42}}

    event: message_stop
    data: {"type":"message_stop"}
    """

    static let done = """
    event: message_start
    data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2400,"output_tokens":1}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done."}}

    event: content_block_stop
    data: {"type":"content_block_stop","index":0}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":3}}
    """

    func image() -> EncodedImage {
        EncodedImage(data: Data([0x89, 0x50]), mediaType: "image/png",
                     space: ImageSpace(imageSize: CGSize(width: 1280, height: 800), screenRect: CGRect(x: 0, y: 0, width: 1440, height: 900)))
    }

    @Test func anthropicComputerToolsetRoundTrip() async throws {
        let transport = ReplayTransport([.init(body: Self.sse), .init(body: Self.done)])
        let model = AnthropicComputerUseModel(config: AnthropicConfig(), credentials: StaticCredentialStore(["anthropic": "test-key"]), transport: transport)
        let session = model.makeSession(system: "sys")
        let t1 = try await session.start(task: "Fill the form", screenshot: image(), context: "")
        #expect(t1.calls.count == 2)
        #expect(t1.calls[0].action == .click(at: CGPoint(x: 640, y: 400), button: .left, count: 1, modifiers: []))
        #expect(t1.calls[1].action == .type("hello"))
        #expect(t1.usage.inputTokens == 1800 && t1.usage.outputTokens == 42 && t1.usage.cacheReadTokens == 1200)
        #expect(!t1.finished)

        // First action failed → second must be reported with the exact not-executed text.
        let t2 = try await session.next(results: [ComputerCallResult(callID: "toolu_1", status: .error("target moved"))],
                                        corrections: ["use the work email"], acknowledgedSafetyChecks: [])
        #expect(t2.finished)

        let bodies = transport.recordedBodies
        #expect(bodies.count == 2)
        let first = bodies[0]
        #expect(first["tools"]?[0]?["type"]?.stringValue == "computer_toolset_20260801")
        #expect(first["tools"]?[0]?["name"] == nil, "the toolset entry has no name")
        #expect(first["temperature"] == nil, "temperature is rejected on 2026-10-21")
        #expect(first["output_config"]?["effort"] != nil)

        let msgs = try #require(bodies[1]["messages"]?.arrayValue)
        #expect(msgs.count == 3, "history is append-only: user, assistant (verbatim), user")
        let assistant = try #require(msgs[1]["content"]?.arrayValue)
        #expect(assistant.contains { $0["type"]?.stringValue == "tool_use" && $0["toolset_name"]?.stringValue == "computer" })
        #expect(assistant.first { $0["id"]?.stringValue == "toolu_1" }?["input"]?["coordinate"]?[0]?.doubleValue == 640)
        let results = try #require(msgs[2]["content"]?.arrayValue)
        #expect(results[0]["tool_use_id"]?.stringValue == "toolu_1")
        #expect(results[0]["toolset_name"]?.stringValue == "computer")
        #expect(results[0]["is_error"]?.boolValue == true)
        #expect(results[0]["content"]?.stringValue == StateRenderer.untrusted("Error: target moved"))
        #expect(results[1]["content"]?.stringValue == "Not executed: an earlier computer action in this turn failed.")
        #expect(results[2]["text"]?.stringValue?.contains("use the work email") == true)

        let req = try #require(transport.requests.first)
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == "test-key")
    }

    @Test func anthropicRefusalSurfacesAsError() async throws {
        let refusal = """
        event: message_start
        data: {"type":"message_start","message":{"model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":1}}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"refusal"},"usage":{"output_tokens":1}}
        """
        let model = AnthropicComputerUseModel(config: AnthropicConfig(), credentials: StaticCredentialStore(["anthropic": "k"]),
                                              transport: ReplayTransport([.init(body: refusal)]))
        await #expect(throws: ProviderError.self) {
            _ = try await model.makeSession(system: "s").start(task: "t", screenshot: image(), context: "")
        }
    }

    @Test func openAIComputerCallBatch() async throws {
        let resp = """
        {"id":"resp_1","status":"completed","output":[
          {"type":"computer_call","call_id":"call_9","actions":[
            {"type":"click","button":"left","x":100,"y":200},
            {"type":"type","text":"hi"},
            {"type":"keypress","keys":["CTRL","S"]},
            {"type":"scroll","x":10,"y":20,"scroll_x":0,"scroll_y":120}
          ],"pending_safety_checks":[]}
        ],"usage":{"input_tokens":900,"output_tokens":30}}
        """
        let transport = ReplayTransport([.init(body: resp), .init(body: #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":1,"output_tokens":1}}"#)])
        let model = OpenAIComputerUseModel(config: OpenAIConfig(), credentials: StaticCredentialStore(["openai": "k"]), transport: transport)
        let s = model.makeSession(system: "sys")
        let t = try await s.start(task: "x", screenshot: image(), context: "")
        #expect(t.calls.map(\.id) == ["call_9#0", "call_9#1", "call_9#2", "call_9#3"])
        #expect(t.calls[0].action == .click(at: CGPoint(x: 100, y: 200), button: .left, count: 1, modifiers: []))
        #expect(t.calls[2].action == .key(KeyCombo(key: "s", modifiers: [.control]), repeatCount: 1))
        #expect(t.calls[3].action == .scroll(at: CGPoint(x: 10, y: 20), dx: 0, dy: 3, modifiers: []))
        _ = try await s.next(results: t.calls.map { ComputerCallResult(callID: $0.id, status: .ok, image: $0.id.hasSuffix("#3") ? image() : nil) },
                             corrections: [], acknowledgedSafetyChecks: [])
        let input = try #require(transport.recordedBodies[1]["input"]?.arrayValue)
        let out = try #require(input.last)
        #expect(out["type"]?.stringValue == "computer_call_output")
        #expect(out["call_id"]?.stringValue == "call_9")
        #expect(out["output"]?["type"]?.stringValue == "computer_screenshot")
    }

    @Test func openAICompatibleLocalModelParsesThinkingOutput() async throws {
        let body = #"{"choices":[{"message":{"content":"<think>reasoning</think>{\"thought\":\"x\",\"status\":\"done\",\"message\":\"ok\",\"actions\":[]}"}}],"usage":{"prompt_tokens":120,"completion_tokens":30}}"#
        let transport = ReplayTransport([.init(body: body)])
        let m = OpenAICompatibleModel(config: OpenAICompatibleConfig(), transport: transport)
        let r = try await m.generate(StructuredRequest(system: "s", messages: [ChatMessage(role: .user, text: "hi")],
                                                       schemaName: "agent_step", schema: Prompts.actionSchema, maxTokens: 100))
        #expect(r.value["status"]?.stringValue == "done")
        #expect(m.descriptor.isLocal)
        let sent = try #require(transport.recordedBodies.first)
        #expect(sent["model"]?.stringValue == "qwen3:0.6b")
        #expect(transport.requests.first?.url?.absoluteString.hasSuffix("/v1/chat/completions") == true)
    }
}

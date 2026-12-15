import Foundation
import Synchronization
import Testing
@testable import OpenDiveCore

/// MOCK SSE transport replays finalized tool calls, never external input.
@Suite("Streaming computer actions")
struct StreamTests {
    private let keyBlock = #"""
    data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"a","name":"key","toolset_name":"computer","input":{}}}
    data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"text\":\"tab\"}"}}
    data: {"type":"content_block_stop","index":0}
    """#
    private let end = #"""
    data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}
    """#

    private func run(_ body: String, limit: Int = 4) async -> (TaskReport, [String], Int) {
        let transport = ReplayTransport([.init(body: body), .init(body: ProviderWireTests.done)])
        let client = AnthropicComputerUseModel(config: .init(), credentials: StaticCredentialStore(["anthropic": "mock"]), transport: transport)
        let sim = ScenarioSuite.practiceDesktop()
        let authority = CancellationAuthority()
        authority.grant()
        var options = OrchestratorOptions()
        options.maxBatchSize = limit
        options.cursor = .init(speed: .instant)
        options.maxRecoveries = 0
        let orch = Orchestrator(observer: sim, backend: sim, authority: authority, grant: .init(allowedApps: ["*"]), options: options)
        let events = Mutex<[String]>([])
        orch.bus.addSink { event in events.withLock { $0.append(event.kindName) } }
        let strategy = ComputerUseStrategy(model: GuardedComputerUseModel(client, ledger: .inMemory()))
        let report = await orch.run(task: .init(instruction: "Press Tab"), strategy: strategy)
        return (report, events.withLock { $0 }, transport.recordedBodies.count)
    }

    @Test func executionPrecedesFinalResponseExactlyOnce() async throws {
        let (r, events, _) = await run(keyBlock + "\n" + end)
        let policy = try #require(events.firstIndex(of: "policy"))
        let execute = try #require(events.firstIndex(of: "executed"))
        let response = try #require(events.firstIndex(of: "model_response"))
        #expect(policy < execute && execute < response)
        #expect(r.actionsExecuted == 1 && r.outcome == .completed)
        #expect(events.contains("frame_skipped"))
    }

    @Test func partialJSONNeverExecutesAndTruncationNeverRetriesExecutedAction() async {
        let partial = keyBlock.split(separator: "\n").dropLast().joined(separator: "\n")
        let (incomplete, _, _) = await run(partial)
        #expect(incomplete.actionsExecuted == 0)
        let (truncated, _, count) = await run(keyBlock)
        #expect(truncated.actionsExecuted == 1 && truncated.outcome == .failed && count == 1)
    }

    @Test func turnLimitSurvivesStreaming() async {
        let next = keyBlock.replacingOccurrences(of: #""index":0"#, with: #""index":1"#)
            .replacingOccurrences(of: #""id":"a""#, with: #""id":"b""#)
        let (report, _, _) = await run([keyBlock, next, end].joined(separator: "\n"), limit: 1)
        #expect(report.actionsExecuted == 1)
    }
}

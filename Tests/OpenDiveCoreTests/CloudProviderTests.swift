import Testing
import Foundation
@testable import OpenDiveCore

/// Free and low-cost cloud providers: presets, pricing, request shape and rate-limit handling.
/// Replay transports only: no credentials or network.
@Suite("Cloud providers")
struct CloudProviderTests {
    static let ok = #"{"choices":[{"message":{"content":"{\"thought\":\"x\",\"status\":\"done\",\"message\":\"ok\",\"actions\":[]}"}}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#
    static func request() -> StructuredRequest {
        StructuredRequest(system: "s", messages: [ChatMessage(role: .user, text: "hi")], schemaName: "agent_step",
                          schema: Prompts.actionSchema, maxTokens: 100)
    }

    @Test func rateLimitedRequestIsRetriedAfterServerHint() async throws {
        let transport = ReplayTransport([.init(status: 429, body: "slow down", headers: ["Retry-After": "0"]), .init(body: Self.ok)])
        let m = OpenAICompatibleModel(config: OpenAICompatibleConfig(), transport: transport)
        let r = try await m.generate(Self.request())
        #expect(r.value["status"]?.stringValue == "done")
        #expect(transport.requests.count == 2)
    }

    @Test func retriesStopAtTheAttemptLimit() async throws {
        var c = OpenAICompatibleConfig()
        c.retryAttempts = 1
        let transport = ReplayTransport([.init(status: 429, body: "slow down", headers: ["Retry-After": "0"]), .init(body: Self.ok)])
        await #expect(throws: ProviderError.self) { try await OpenAICompatibleModel(config: c, transport: transport).generate(Self.request()) }
        #expect(transport.requests.count == 1)
    }

    @Test func trialRequiresOfficialFreeRouteAndConfirmedGeminiProject() throws {
        let gemini = try #require(ProviderEntry.presets.first { $0.id == "gemini" })
        let flash = "gemini-3.5-flash-lite"
        #expect(throws: ProviderError.self) { try TrialTransport(provider: gemini, model: flash, limit: 2) }
        _ = try TrialTransport(provider: gemini, model: flash, limit: 2, freeGeminiProject: true)
        var router = try #require(ProviderEntry.presets.first { $0.id == "openrouter" })
        let free = "google/gemma-4-31b-it:free"
        #expect(throws: ProviderError.self) { try TrialTransport(provider: router, model: "google/gemma-4-31b-it", limit: 2) }
        #expect(throws: ProviderError.self) { try TrialTransport(provider: router, model: free, limit: 0) }
        router.baseURL = "https://example.invalid/v1"
        #expect(throws: ProviderError.self) { try TrialTransport(provider: router, model: free, limit: 1) }
        for entry in ProviderEntry.presets where ["sarvam", "openai"].contains(entry.id) {
            #expect(throws: ProviderError.self) { try TrialTransport(provider: entry, model: free, limit: 1) }
        }
    }

    @Test func trialStopsAtLimitOrFirstProviderError() async throws {
        let router = try #require(ProviderEntry.presets.first { $0.id == "openrouter" })
        let free = "google/gemma-4-31b-it:free"
        for status in [200, 429, 503] {
            let transport = ReplayTransport([.init(status: status, body: Self.ok), .init(body: Self.ok)])
            let trial = try TrialTransport(provider: router, model: free, limit: status == 200 ? 1 : 6, transport: transport)
            let factory = ProviderFactory(credentials: StaticCredentialStore(["openrouter": "test-key"]),
                                          transport: trial, ledger: SpendLedger(limits: SpendLimits()))
            let model = try #require(factory.structured(router, free))
            if status == 200 { _ = try await model.generate(Self.request()) }
            else { await #expect(throws: ProviderError.self) { try await model.generate(Self.request()) } }
            await #expect(throws: ProviderError.self) { try await model.generate(Self.request()) }
            #expect(transport.requests.count == 1)
            let record = await trial.record
            #expect(record.attempts == 1 && record.status == (status == 200 ? "request-limit" : "http-\(status)"))
        }
    }

    @Test func clientErrorsAreNotRetried() async throws {
        let transport = ReplayTransport([.init(status: 400, body: "bad"), .init(body: Self.ok)])
        await #expect(throws: ProviderError.self) {
            try await OpenAICompatibleModel(config: OpenAICompatibleConfig(), transport: transport).generate(Self.request())
        }
        #expect(transport.requests.count == 1)
    }

    @Test func openAIStructuredCallsUseMaxCompletionTokens() async throws {
        let transport = ReplayTransport([.init(body: Self.ok)])
        let factory = ProviderFactory(credentials: StaticCredentialStore(["openai": "test-key"]), transport: transport,
                                      ledger: SpendLedger(limits: SpendLimits()))
        let entry = try #require(ProviderEntry.presets.first { $0.id == "openai" })
        let m = try #require(factory.structured(entry, "gpt-5.4-nano"))
        _ = try await m.generate(Self.request())
        let body = try #require(transport.recordedBodies.first)
        #expect(body["max_completion_tokens"]?.intValue == 100)
        #expect(body["max_tokens"] == nil)
        #expect(body["reasoning_effort"]?.stringValue == "low")
    }

    @Test func freeTierPresetsAreZeroPricedAndUseTheirOwnKeys() throws {
        #expect(EnvironmentCredentialStore.variables["nvidia"] == "NVIDIA_API_KEY")
        #expect(EnvironmentCredentialStore.variables["sarvam"] == "SARVAM_API_KEY")
        for id in ["nvidia", "openrouter", "sarvam", "gemini"] {
            let e = try #require(ProviderEntry.presets.first { $0.id == id })
            #expect(e.credentialKey == id)
            #expect(!e.isLocal)
            #expect(e.connectionIssue() == nil)
        }
        let nvidia = try #require(ProviderEntry.presets.first { $0.id == "nvidia" })
        for m in nvidia.models { #expect(CapabilityNegotiation.descriptor(nvidia, m).pricing?.inputPerMTok == 0) }
        let router = try #require(ProviderEntry.presets.first { $0.id == "openrouter" })
        #expect(router.models.allSatisfy { $0.hasSuffix(":free") })
        let sarvam = try #require(ProviderEntry.presets.first { $0.id == "sarvam" })
        #expect((CapabilityNegotiation.descriptor(sarvam, "sarvam-105b").pricing?.outputPerMTok ?? 0) > 0)
    }
}

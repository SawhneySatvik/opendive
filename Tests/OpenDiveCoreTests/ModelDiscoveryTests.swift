import Foundation
import Testing
@testable import OpenDiveCore

/// Offline endpoint fixtures. No actual Keychain or model calls.
@Suite("Bring your own model")
struct ModelDiscoveryTests {
    let credentials = StaticCredentialStore(["openai": "fixture-key", "anthropic": "fixture-key"])

    @Test func listingDoesNotSendTaskDataOrMergeStalePresets() async throws {
        let entry = try #require(OpenDiveSettings().provider("openai"))
        let http = ReplayTransport([.init(body: #"{"data":[{"id":"org/mini"},{"id":"org/mini"},{"id":"big"},{"id":"bad\nid"},{"id":"fixture-key"}]}"#)])
        let found = try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
        #expect(http.requests.count == 1)
        let request = try #require(http.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(request.httpBody == nil)
        #expect(entry.choices(for: .semantic, fetched: found) == ["big", "org/mini"])
        #expect(entry.choices(for: .planner, fetched: []) == [])
        #expect(entry.choices(for: .planner, fetched: nil) == entry.models.sorted())
        #expect(entry.choices(for: .computerUse, fetched: found).isEmpty)
        #expect(entry.choices(for: .localVision, fetched: found).isEmpty)
    }

    @Test func anthropicUsesItsOwnHeaders() async throws {
        let entry = try #require(OpenDiveSettings().provider("anthropic"))
        let http = ReplayTransport([.init(body: #"{"data":[{"id":"example"}]}"#)])
        let found = try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
        #expect(found.map(\.id) == ["example"])
        let request = try #require(http.requests.first)
        #expect(request.url?.path == "/v1/models")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "fixture-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func discoveryHonorsPrivacyAndCredentialBoundaries() async throws {
        var entry = try #require(OpenDiveSettings().provider("openai"))
        let http = ReplayTransport([])
        var privacy = PrivacySettings()
        privacy.localOnly = true
        await #expect(throws: ProviderError.self) {
            try await ModelDiscovery.list(entry, credentials: credentials, privacy: privacy, transport: http)
        }
        await #expect(throws: ProviderError.self) {
            try await ModelDiscovery.list(entry, credentials: StaticCredentialStore([:]), transport: http)
        }
        entry.enabled = false
        await #expect(throws: ProviderError.self) {
            try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
        }
        entry.enabled = true
        entry.baseURL = "https://other.example/v1"
        await #expect(throws: ProviderError.self) {
            try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
        }
        #expect(http.requests.isEmpty)
    }

    @Test func remoteErrorsAreRedactedAndMalformedListsFail() async throws {
        let entry = try #require(OpenDiveSettings().provider("openai"))
        let http = ReplayTransport([.init(status: 401, body: "fixture-key rejected"), .init(body: "{}")])
        do {
            _ = try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
            Issue.record("Accepted HTTP 401")
        } catch {
            #expect(String(describing: error).contains("401"))
            #expect(!String(describing: error).contains("fixture-key"))
        }
        await #expect(throws: ProviderError.self) {
            try await ModelDiscovery.list(entry, credentials: credentials, transport: http)
        }
    }

    @Test func customProviderAndSeparateRolesSurviveRelaunch() throws {
        let custom = ProviderEntry(id: "custom-1", kind: .openaiCompatible, name: "My server",
                                   baseURL: "https://models.example/v1", isLocal: false,
                                   enabled: true, credentialKey: UUID().uuidString)
        var settings = OpenDiveSettings()
        settings.providers.append(custom)
        settings.roles.semantic = ModelRef(provider: custom.id, model: "org/routine")
        settings.roles.planner = ModelRef(provider: custom.id, model: "org/large")
        let saved = try settings.encoded()
        let restored = try OpenDiveSettings.decode(saved)
        #expect(restored.roles == settings.roles)
        #expect(restored.provider(custom.id)?.credentialKey == custom.credentialKey)
        #expect(!ModelDiscovery.validID("multi\nline"))
        #expect(!ModelDiscovery.validID("sk-" + String(repeating: "x", count: 35)))
        #expect(ModelDiscovery.validID("team/demo-model:free"))
    }

    @Test func trustedPlaintextServerCannotReceiveAKey() throws {
        var server = try #require(OpenDiveSettings().provider("vllm"))
        server.baseURL = "http://192.168.0.2:8000/v1"
        server.trustedServerURL = server.baseURL
        #expect(server.connectionIssue() == nil)
        server.credentialKey = "example"
        #expect(server.connectionIssue() != nil)
    }
}

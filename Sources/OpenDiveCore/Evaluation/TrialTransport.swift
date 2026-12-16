import Foundation

/// One synthetic trial. Fixed endpoints and IDs prevent fallback to paid models.
/// The operator must verify account eligibility before running a hosted trial.
public actor TrialTransport: HTTPTransport {
    public struct Record: Codable, Sendable {
        public var attempts = 0
        public var returnedModels: [String] = []
        public var status: String?
    }

    private let transport: any HTTPTransport
    private let endpoint: URL
    private let model: String
    private let limit: Int
    public private(set) var record = Record()

    public init(provider: ProviderEntry, model: String, limit: Int, freeGeminiProject: Bool = false,
                transport: any HTTPTransport = URLSessionTransport()) throws {
        let allowed: Bool
        switch provider.id {
        case "openrouter": allowed = ProviderEntry.Free.openRouter.contains(model) && model.hasSuffix(":free")
        case "nvidia": allowed = ["nvidia/nemotron-3.5-lightning-30b-a3b", "minimaxai/minimax-m3.1-flash"].contains(model)
        case "gemini": allowed = freeGeminiProject && model == "gemini-3.5-flash-lite"
        default: allowed = false
        }
        guard allowed, (1...12).contains(limit),
              let preset = ProviderEntry.presets.first(where: { $0.id == provider.id }),
              provider.baseURL == preset.baseURL, provider.credentialKey == preset.credentialKey,
              provider.kind == .openaiCompatible, !provider.isLocal,
              let base = URL(string: preset.baseURL) else {
            throw ProviderError.unsupported("Check the free model ID, account tier, official endpoint and request limit (1–12).")
        }
        self.transport = transport
        endpoint = base.appendingPathComponent("chat/completions")
        self.model = model
        self.limit = limit
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse, HTTPTiming) {
        guard record.status == nil else { throw ProviderError.budgetExceeded }
        guard record.attempts < limit else { record.status = "request-limit"; throw ProviderError.budgetExceeded }
        guard request.url == endpoint, request.httpMethod == "POST", let data = request.httpBody,
              let payload = try? JSONValue.parse(data), payload["model"]?.stringValue == model,
              payload["models"] == nil, payload["plugins"] == nil, payload["tools"] == nil else {
            throw ProviderError.unsupported("Unexpected benchmark request")
        }
        record.attempts += 1
        let result: (Data, HTTPURLResponse, HTTPTiming)
        do { result = try await transport.send(request) }
        catch {
            record.status = (error as? URLError)?.code == .timedOut ? "timeout" : "transport"
            throw error
        }
        guard (200..<300).contains(result.1.statusCode) else {
            record.status = "http-\(result.1.statusCode)"
            throw ProviderError.http(status: result.1.statusCode, body: "Benchmark paused")
        }
        let response = try? JSONValue.parse(result.0)
        if let name = response?["model"]?.stringValue, ModelDiscovery.validID(name),
           !record.returnedModels.contains(name) { record.returnedModels.append(name) }
        if let price = response?["usage"]?["cost"]?.doubleValue, price > 0 {
            record.status = "unexpected-charge"
            throw ProviderError.budgetExceeded
        }
        return result
    }

    public func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        throw ProviderError.unsupported("Trial transport accepts structured requests only")
    }
}

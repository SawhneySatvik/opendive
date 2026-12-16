import Foundation

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    /// Claude Messages API (computer use + structured output).
    case anthropic
    /// OpenAI Responses API (computer use) and Chat Completions (structured output).
    case openai
    /// Any `/v1/chat/completions` server: Ollama, LM Studio, llama.cpp, vLLM, OpenRouter, Gemini…
    case openaiCompatible
    /// Apple's on-device foundation model (Apple Intelligence; macOS 26+).
    case appleOnDevice
}

/// A configured model endpoint. Holds no secrets: `credentialKey` names a Keychain item.
public struct ProviderEntry: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: ProviderKind
    public var name: String
    public var baseURL: String
    /// Self-hosted service, including an explicitly trusted private server. Verify location separately.
    public var isLocal: Bool
    public var trustedServerURL: String?
    public var enabled: Bool
    public var credentialKey: String?
    /// Known or discovered model ids.
    public var models: [String]
    /// Models known to accept images.
    public var visionModels: [String]
    /// Models with a native computer-use tool.
    public var computerUseModels: [String]
    /// Use `response_format: json_schema` (OpenAI-compatible servers that support it).
    public var jsonSchemaMode: Bool
    /// Per-model prices (USD per million tokens) for OpenAI-compatible remote providers.
    public var pricing: [String: Pricing]
    public var note: String

    public init(id: String, kind: ProviderKind, name: String, baseURL: String, isLocal: Bool, enabled: Bool, credentialKey: String?,
                models: [String] = [], visionModels: [String] = [], computerUseModels: [String] = [], jsonSchemaMode: Bool = true,
                pricing: [String: Pricing] = [:], note: String = "") {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.isLocal = isLocal
        self.enabled = enabled
        self.credentialKey = credentialKey
        self.models = models
        self.visionModels = visionModels
        self.computerUseModels = computerUseModels
        self.jsonSchemaMode = jsonSchemaMode
        self.pricing = pricing
        self.note = note
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, name, baseURL, isLocal, trustedServerURL, enabled, credentialKey, models, visionModels, computerUseModels, jsonSchemaMode, pricing, note
    }

    /// Tolerant decoding: a hand-written custom endpoint needs only id, kind and baseURL.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(ProviderKind.self, forKey: .kind)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        trustedServerURL = try c.decodeIfPresent(String.self, forKey: .trustedServerURL)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        let host = URL(string: baseURL)?.host ?? ""
        isLocal = try c.decodeIfPresent(Bool.self, forKey: .isLocal) ?? ["127.0.0.1", "localhost", "::1"].contains(host)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        credentialKey = try c.decodeIfPresent(String.self, forKey: .credentialKey)
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        visionModels = try c.decodeIfPresent([String].self, forKey: .visionModels) ?? []
        computerUseModels = try c.decodeIfPresent([String].self, forKey: .computerUseModels) ?? []
        jsonSchemaMode = try c.decodeIfPresent(Bool.self, forKey: .jsonSchemaMode) ?? true
        pricing = try c.decodeIfPresent([String: Pricing].self, forKey: .pricing) ?? [:]
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    public var needsKey: Bool { credentialKey != nil }

    public var isOnDevice: Bool {
        kind == .appleOnDevice || (kind == .openaiCompatible && isLocal &&
            ["127.0.0.1", "localhost", "[::1]", "::1"].contains(URL(string: baseURL)?.host?.lowercased() ?? ""))
    }

    public var isPrivateServer: Bool {
        guard kind == .openaiCompatible, let host = URL(string: baseURL)?.host else { return false }
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
    }

    public func connectionIssue(_ privacy: PrivacySettings = .init(), images: Bool = false) -> String? {
        if kind == .appleOnDevice { return nil }
        guard let u = URLComponents(string: baseURL), let host = u.host, !host.isEmpty,
              ["http", "https"].contains(u.scheme), u.user == nil, u.password == nil,
              u.query == nil, u.fragment == nil else { return "Invalid endpoint. Keep credentials in Keychain." }
        // Never send a built-in provider's Keychain or environment key to a different service.
        if let key = credentialKey, let preset = Self.presets.first(where: { $0.credentialKey == key }),
           baseURL != preset.baseURL {
            return "This provider key is tied to its original endpoint. Add a custom endpoint with a separate key."
        }
        if isOnDevice { return nil }
        if needsKey && u.scheme != "https" { return "Keyed remote endpoints require HTTPS" }
        if privacy.localOnly { return "Local-only mode blocks off-device connections" }
        if images && !privacy.allowRemoteScreenshots { return "Off-device screenshots are disabled" }
        if isLocal || isPrivateServer {
            guard isLocal && isPrivateServer && trustedServerURL == baseURL else {
                return "Choose a loopback address or explicitly trust this private server"
            }
        } else if u.scheme != "https" { return "Remote endpoints require HTTPS" }
        return nil
    }

    /// A fetched list replaces suggestions for this session, including when the endpoint is empty.
    public func choices(for role: ModelRole, fetched: [ModelDiscovery.Found]?) -> [String] {
        let ids = fetched?.map(\.id) ?? models
        return Set(ids).filter { CapabilityNegotiation.eligible(self, $0, for: role) }.sorted()
    }

    public static let presets: [ProviderEntry] = [
        ProviderEntry(id: "anthropic", kind: .anthropic, name: "Anthropic Claude", baseURL: "https://api.anthropic.com", isLocal: false,
                      enabled: true, credentialKey: "anthropic",
                      models: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"],
                      visionModels: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2"],
                      computerUseModels: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-fable-5-2"],
                      note: "Bring your own key. Computer use via computer_toolset_20260801."),
        ProviderEntry(id: "openai", kind: .openai, name: "OpenAI", baseURL: "https://api.openai.com/v1", isLocal: false, enabled: true,
                      credentialKey: "openai", models: ["gpt-6.2-sol"], visionModels: ["gpt-6.2-sol"], computerUseModels: ["gpt-6.2-sol"],
                      note: "Bring your own key. Responses API computer tool."),
        ProviderEntry(id: "ollama", kind: .openaiCompatible, name: "Ollama", baseURL: "http://127.0.0.1:11434/v1", isLocal: true,
                      enabled: true, credentialKey: nil, note: "Runs on this Mac. Pull models with `ollama pull`; OpenDive never downloads weights."),
        ProviderEntry(id: "lmstudio", kind: .openaiCompatible, name: "LM Studio", baseURL: "http://127.0.0.1:1234/v1", isLocal: true,
                      enabled: false, credentialKey: nil, note: "Start the local server in LM Studio."),
        ProviderEntry(id: "llamacpp", kind: .openaiCompatible, name: "llama.cpp server", baseURL: "http://127.0.0.1:8080/v1", isLocal: true,
                      enabled: false, credentialKey: nil, note: "llama-server with --jinja."),
        ProviderEntry(id: "vllm", kind: .openaiCompatible, name: "vLLM", baseURL: "http://127.0.0.1:8000/v1", isLocal: true,
                      enabled: false, credentialKey: nil, note: "Use the OpenAI-compatible /v1 endpoint on this Mac or a trusted private server."),
        ProviderEntry(id: "apple", kind: .appleOnDevice, name: "Apple on-device model", baseURL: "", isLocal: true, enabled: true,
                      credentialKey: nil, models: ["system"], note: "Requires Apple Intelligence. Text only."),
        ProviderEntry(id: "openrouter", kind: .openaiCompatible, name: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", isLocal: false,
                      enabled: false, credentialKey: "openrouter", models: Free.openRouter, visionModels: Free.openRouterVision,
                      pricing: Free.zero(Free.openRouter),
                      note: "Remote; many models. Models ending in :free cost nothing but are rate-limited (about 50 requests a day without credits)."),
        ProviderEntry(id: "gemini", kind: .openaiCompatible, name: "Google Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
                      isLocal: false, enabled: false, credentialKey: "gemini", models: ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemma-4-31b-it"],
                      visionModels: ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemma-4-31b-it"],
                      note: "Remote, OpenAI-compatible endpoint. The free tier is rate-limited; Google bills keys that have billing enabled."),
        ProviderEntry(id: "nvidia", kind: .openaiCompatible, name: "NVIDIA NIM", baseURL: "https://integrate.api.nvidia.com/v1", isLocal: false,
                      enabled: false, credentialKey: "nvidia", models: Free.nvidia, visionModels: Free.nvidiaVision,
                      pricing: Free.zero(Free.nvidia),
                      note: "Remote, OpenAI-compatible. Free development access with rate limits."),
        ProviderEntry(id: "sarvam", kind: .openaiCompatible, name: "Sarvam AI", baseURL: "https://api.sarvam.ai/v1", isLocal: false,
                      enabled: false, credentialKey: "sarvam", models: ["sarvam-105b"],
                      pricing: ["sarvam-105b": Pricing(inputPerMTok: 0.12, outputPerMTok: 0.29)],
                      note: "Remote, OpenAI-compatible. Paid per token (prices converted from INR, approximate)."),
    ]

    /// Free-tier model ids verified against each provider's model list on 2026-12-16.
    public enum Free {
        public static let openRouter = ["nvidia/nemotron-3.5-super-vl:free", "z-ai/glm-5.3:free", "google/gemma-4-31b-it:free",
                                        "meta/muse-ember-1.1:free", "liquid/lfm-3-1.7b:free"]
        public static let openRouterVision = ["nvidia/nemotron-3.5-super-vl:free", "google/gemma-4-31b-it:free", "meta/muse-ember-1.1:free"]
        public static let nvidia = ["nvidia/nemotron-3.5-lightning-30b-a3b", "qwen/qwen4-35b-a3b", "z-ai/glm-5.3-flash",
                                    "minimaxai/minimax-m3.1-flash", "nvidia/nemotron-3.5-super-vl-120b-a12b", "google/gemma-3-12b-it"]
        public static let nvidiaVision = ["nvidia/nemotron-3.5-super-vl-120b-a12b", "google/gemma-3-12b-it"]
        public static func zero(_ ids: [String]) -> [String: Pricing] {
            Dictionary(uniqueKeysWithValues: ids.map { ($0, Pricing(inputPerMTok: 0, outputPerMTok: 0)) })
        }
    }
}

extension RoleAssignments {
    public static var defaults: RoleAssignments {
        var r = RoleAssignments()
        r.computerUse = ModelRef(provider: "anthropic", model: "claude-sonnet-5-5")
        r.semantic = ModelRef(provider: "anthropic", model: "claude-haiku-5-5")
        r.planner = ModelRef(provider: "anthropic", model: "claude-haiku-5-5")
        return r
    }
}

/// Model-specific adjustments for OpenAI-compatible local models.
public enum ModelHints {
    static let visionMarkers = ["vl", "vision", "llava", "gemma3", "minicpm-v", "moondream", "pixtral", "qwen2.5vl", "qwen3-vl", "mllama", "ui-tars", "llama4"]

    public static func looksVisual(_ model: String) -> Bool {
        let m = model.lowercased()
        return visionMarkers.contains { m.contains($0) }
    }

    /// Qwen3 hybrid-thinking models answer faster and more reliably with thinking off for actions.
    public static func systemSuffix(_ model: String) -> String {
        model.lowercased().hasPrefix("qwen3") ? "\n/no_think" : ""
    }
}

/// What a configured model can do, derived from its provider kind and declared/discovered traits.
public enum CapabilityNegotiation {
    public static func descriptor(_ e: ProviderEntry, _ model: String) -> ModelDescriptor {
        var c = ProviderCapabilities()
        c.localExecution = e.isLocal
        c.structuredOutput = true
        c.usageReporting = e.kind != .appleOnDevice
        let vision = e.visionModels.contains(model) || (e.kind == .openaiCompatible && ModelHints.looksVisual(model))
        c.visualInput = vision
        switch e.kind {
        case .anthropic:
            c.textStreaming = true; c.toolCalling = true; c.contextCaching = true
            c.nativeComputerUse = e.computerUseModels.contains(model); c.actionBatching = c.nativeComputerUse
        case .openai:
            c.textStreaming = true; c.toolCalling = true
            c.nativeComputerUse = e.computerUseModels.contains(model); c.actionBatching = c.nativeComputerUse
        case .openaiCompatible:
            c.toolCalling = true
        case .appleOnDevice:
            c.visualInput = false
        }
        let pricing: Pricing? = e.isLocal ? Pricing(inputPerMTok: 0, outputPerMTok: 0)
            : (e.pricing[model] ?? (e.kind == .anthropic ? Pricing.anthropic[model] : nil))
        return ModelDescriptor(provider: e.id, model: model, capabilities: c, pricing: pricing,
                               imageLimits: e.kind == .anthropic ? .claudeHighRes : .generic, isLocal: e.isLocal)
    }

    public static func eligible(_ e: ProviderEntry, _ model: String, for role: ModelRole) -> Bool {
        let d = descriptor(e, model)
        switch role {
        case .computerUse: return d.capabilities.nativeComputerUse
        case .semantic, .planner: return d.capabilities.structuredOutput
        case .localVision: return e.isLocal && e.kind == .openaiCompatible && d.capabilities.visualInput
        }
    }
}

/// The models assembled from settings for one task.
public struct ModelSuite: Sendable {
    public var computerUse: (any ComputerUseModel)?
    public var semantic: (any StructuredModel)?
    public var planner: (any StructuredModel)?
    public var localVision: (any StructuredModel)?
    /// Each alternative carries one approved, guarded role. Explicit model
    /// architectures and direct benchmark runs only use the assigned suite.
    var alternatives: [ModelSuite] = []
    /// Human-readable reasons a role is unavailable.
    public var issues: [String] = []
    public init() {}

    public var semanticIsLocal: Bool { semantic?.descriptor.isLocal ?? false }
    public var isEmpty: Bool { computerUse == nil && semantic == nil && planner == nil && localVision == nil }

    public func describe() -> [String] {
        var out: [String] = []
        if let m = computerUse { out.append("computer use: \(m.descriptor.provider)/\(m.descriptor.model)") }
        if let m = semantic { out.append("semantic: \(m.descriptor.provider)/\(m.descriptor.model)\(m.descriptor.isLocal ? " (local)" : "")") }
        if let m = planner { out.append("planner: \(m.descriptor.provider)/\(m.descriptor.model)\(m.descriptor.isLocal ? " (local)" : "")") }
        if let m = localVision { out.append("local vision: \(m.descriptor.provider)/\(m.descriptor.model)") }
        return out
    }
}

/// Builds provider clients from settings. Platform-specific providers (Apple's on-device model)
/// are injected by the macOS layer.
public struct ProviderFactory: Sendable {
    public typealias StructuredBuilder = @Sendable (ProviderEntry, String) -> (any StructuredModel)?
    public let credentials: any CredentialStore
    public let transport: any HTTPTransport
    public let ledger: SpendLedger
    public var appleOnDevice: StructuredBuilder?

    public init(credentials: any CredentialStore, transport: any HTTPTransport = URLSessionTransport(), ledger: SpendLedger,
                appleOnDevice: StructuredBuilder? = nil) {
        self.credentials = credentials
        self.transport = transport
        self.ledger = ledger
        self.appleOnDevice = appleOnDevice
    }

    public func makeSuite(_ s: OpenDiveSettings) -> ModelSuite {
        var suite = ModelSuite()
        func resolve(_ role: ModelRole, alternative: ModelRef? = nil) -> (ProviderEntry, String)? {
            guard let ref = alternative ?? s.roles[role] else { return nil }
            guard let e = s.provider(ref.provider) else { suite.issues.append("\(role.title): provider \"\(ref.provider)\" is not configured"); return nil }
            guard e.enabled else { suite.issues.append("\(role.title): \(e.name) is turned off"); return nil }
            if let issue = e.connectionIssue(s.privacy, images: role == .localVision || role == .computerUse) {
                suite.issues.append("\(role.title): \(issue)")
                return nil
            }
            if let k = e.credentialKey, credentials.apiKey(for: k) == nil {
                suite.issues.append("\(role.title): no API key for \(e.name)"); return nil
            }
            guard CapabilityNegotiation.eligible(e, ref.model, for: role) else {
                suite.issues.append("\(role.title): \(ref.model) cannot fill this role"); return nil
            }
            return (e, ref.model)
        }
        if let (e, m) = resolve(.computerUse) {
            if !s.privacy.allowRemoteScreenshots && !e.isLocal {
                suite.issues.append("Computer use: sending screenshots to remote providers is turned off")
            } else if let cu = computerUse(e, m) {
                suite.computerUse = GuardedComputerUseModel(cu, ledger: ledger)
            }
        }
        for role in [ModelRole.semantic, .planner, .localVision] {
            guard let (e, m) = resolve(role), let model = structured(e, m) else { continue }
            let guarded = GuardedStructuredModel(model, ledger: ledger)
            switch role {
            case .semantic: suite.semantic = guarded
            case .planner: suite.planner = guarded
            default: suite.localVision = guarded
            }
        }
        if s.routing.mode != .assigned {
            for choice in Set(s.routing.approved) {
                let role = choice.role, ref = choice.ref
                guard role != .planner, let assigned = s.roles[role], assigned != ref,
                      let primary = s.provider(assigned.provider), let entry = s.provider(ref.provider),
                      primary.isLocal == entry.isLocal, entry.baseURL == choice.endpoint,
                      ModelDiscovery.validID(ref.model), let (e, m) = resolve(role, alternative: ref) else { continue }
                var option = ModelSuite()
                if role == .computerUse, suite.computerUse != nil, let model = computerUse(e, m) {
                    option.computerUse = GuardedComputerUseModel(model, ledger: ledger)
                } else if role == .localVision, suite.localVision != nil, let model = structured(e, m) {
                    option.localVision = GuardedStructuredModel(model, ledger: ledger)
                } else if role == .semantic, suite.semantic != nil, let model = structured(e, m) {
                    option.semantic = GuardedStructuredModel(model, ledger: ledger)
                } else { continue }
                suite.alternatives.append(option)
            }
        }
        return suite
    }

    public func computerUse(_ e: ProviderEntry, _ model: String) -> (any ComputerUseModel)? {
        guard e.connectionIssue() == nil else { return nil }
        switch e.kind {
        case .anthropic:
            var c = AnthropicConfig(); c.model = model
            if let u = URL(string: e.baseURL) { c.baseURL = u }
            return AnthropicComputerUseModel(config: c, credentials: credentials, transport: transport)
        case .openai:
            var c = OpenAIConfig(); c.model = model
            if let u = URL(string: e.baseURL) { c.baseURL = u }
            c.pricing = e.pricing[model]
            return OpenAIComputerUseModel(config: c, credentials: credentials, transport: transport)
        default:
            return nil
        }
    }

    public func structured(_ e: ProviderEntry, _ model: String) -> (any StructuredModel)? {
        guard e.connectionIssue() == nil else { return nil }
        switch e.kind {
        case .anthropic:
            var c = AnthropicConfig(); c.model = model; c.effort = "low"
            if let u = URL(string: e.baseURL) { c.baseURL = u }
            return AnthropicStructuredModel(config: c, credentials: credentials, transport: transport)
        case .openai, .openaiCompatible:
            var c = OpenAICompatibleConfig()
            c.providerName = e.id
            c.model = model
            guard let u = URL(string: e.baseURL) else { return nil }
            c.baseURL = u
            c.credentialKey = e.credentialKey
            c.isLocal = e.isLocal
            c.supportsImages = CapabilityNegotiation.descriptor(e, model).capabilities.visualInput
            c.jsonSchemaResponseFormat = e.jsonSchemaMode
            c.systemSuffix = ModelHints.systemSuffix(model)
            c.pricing = e.pricing[model]
            c.timeoutSeconds = e.isLocal ? 120 : 60
            if e.kind == .openai {
                c.maxTokensField = "max_completion_tokens"
                c.extraBody["reasoning_effort"] = "low"
            }
            return OpenAICompatibleModel(config: c, credentials: credentials, transport: transport)
        case .appleOnDevice:
            return appleOnDevice?(e, model)
        }
    }

    /// Router profiles for the routes the suite can serve, with priors from model locality/pricing.
    public static func routeProfiles(_ suite: ModelSuite, unknownPriceEstimateUSD: Double = SpendLimits().unknownPriceEstimateUSD) -> [RouteProfile] {
        var p = [RouteProfile(route: .deterministic, available: true, isRemote: false, requiresVision: false, priorLatencyMs: 5,
                              costPerStepUSD: 0, priorSuccesses: 9, priorFailures: 1)]
        func stepCost(_ d: ModelDescriptor, input: Int, output: Int) -> Double {
            guard !d.isLocal else { return 0 }
            return d.pricing?.cost(ModelUsage(inputTokens: input, outputTokens: output)) ?? unknownPriceEstimateUSD
        }
        if let m = suite.semantic {
            let d = m.descriptor
            p.append(RouteProfile(route: d.isLocal ? .semanticLocal : .semanticRemote, available: true, isRemote: !d.isLocal,
                                  requiresVision: false, priorLatencyMs: d.isLocal ? 1800 : 1400,
                                  costPerStepUSD: stepCost(d, input: 3000, output: 300),
                                  priorSuccesses: d.isLocal ? 6 : 8.5, priorFailures: d.isLocal ? 4 : 1.5))
        }
        if let m = suite.localVision {
            p.append(RouteProfile(route: .visualLocal, available: true, isRemote: false, requiresVision: true, priorLatencyMs: 4000,
                                  costPerStepUSD: 0, priorSuccesses: 5, priorFailures: 5))
            _ = m
        }
        if let m = suite.computerUse {
            p.append(RouteProfile(route: .visualRemote, available: true, isRemote: true, requiresVision: true, priorLatencyMs: 2600,
                                  costPerStepUSD: stepCost(m.descriptor, input: 4000, output: 400),
                                  priorSuccesses: 8, priorFailures: 2))
        }
        return p
    }
}

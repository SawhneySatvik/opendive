import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// What a provider/model can actually do. Strategies negotiate against these flags and fall back
/// explicitly instead of assuming every model supports every modality.
public struct ProviderCapabilities: Codable, Sendable, Hashable {
    public var visualInput = false
    public var streamingAudioInput = false
    /// Continuous or incremental image input inside one persistent session.
    public var incrementalImageInput = false
    public var textStreaming = false
    public var structuredOutput = false
    public var toolCalling = false
    public var nativeComputerUse = false
    public var actionBatching = false
    /// Server-side conversation state (e.g. previous_response_id, message threads).
    public var sessionPersistence = false
    public var cancellation = true
    public var contextCaching = false
    public var usageReporting = false
    public var localExecution = false

    public init() {}

    public var summary: [String: Bool] {
        ["visual_input": visualInput, "streaming_audio_input": streamingAudioInput, "incremental_image_input": incrementalImageInput,
         "text_streaming": textStreaming, "structured_output": structuredOutput, "tool_calling": toolCalling,
         "native_computer_use": nativeComputerUse, "action_batching": actionBatching, "session_persistence": sessionPersistence,
         "cancellation": cancellation, "context_caching": contextCaching, "usage_reporting": usageReporting,
         "local_execution": localExecution]
    }
}

/// USD per million tokens. Values are configuration, never fetched; unknown prices stay nil and
/// cost is then reported as unknown rather than zero.
public struct Pricing: Codable, Sendable, Hashable {
    public var inputPerMTok: Double
    public var outputPerMTok: Double
    public var cacheReadPerMTok: Double?
    public var cacheWritePerMTok: Double?

    public init(inputPerMTok: Double, outputPerMTok: Double, cacheReadPerMTok: Double? = nil, cacheWritePerMTok: Double? = nil) {
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
        self.cacheReadPerMTok = cacheReadPerMTok
        self.cacheWritePerMTok = cacheWritePerMTok
    }

    public func cost(_ u: ModelUsage) -> Double {
        let cr = cacheReadPerMTok ?? inputPerMTok
        let cw = cacheWritePerMTok ?? inputPerMTok * 1.25
        return (Double(u.inputTokens) * inputPerMTok + Double(u.outputTokens) * outputPerMTok
            + Double(u.cacheReadTokens) * cr + Double(u.cacheWriteTokens) * cw) / 1_000_000
    }

    /// Anthropic first-party list prices as documented in the Claude API skill (cached 2026-11-03).
    /// Cache writes assume the standard 1.25× input multiplier for 5-minute caching.
    public static let anthropic: [String: Pricing] = [
        "claude-opus-5-5": Pricing(inputPerMTok: 4, outputPerMTok: 20, cacheReadPerMTok: 0.20),
        "claude-sonnet-5-5": Pricing(inputPerMTok: 2, outputPerMTok: 10, cacheReadPerMTok: 0.10),
        "claude-haiku-5-5": Pricing(inputPerMTok: 0.10, outputPerMTok: 0.50),
        "claude-fable-5-2": Pricing(inputPerMTok: 8, outputPerMTok: 40, cacheReadPerMTok: 0.20),
    ]
}

public struct ModelUsage: Codable, Sendable, Hashable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cacheReadTokens = 0
    public var cacheWriteTokens = 0
    /// Nil when pricing for the model is unknown.
    public var costUSD: Double?

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, costUSD: Double? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.costUSD = costUSD
    }
}

public struct ModelLatency: Codable, Sendable, Hashable {
    public var totalMs: Double
    /// Time to first byte of the HTTP response.
    public var firstByteMs: Double?
    /// Time to first streamed content token.
    public var firstTokenMs: Double?
    /// Time until the first complete, executable action was available (streaming only).
    public var firstActionMs: Double?

    public init(totalMs: Double, firstByteMs: Double? = nil, firstTokenMs: Double? = nil, firstActionMs: Double? = nil) {
        self.totalMs = totalMs
        self.firstByteMs = firstByteMs
        self.firstTokenMs = firstTokenMs
        self.firstActionMs = firstActionMs
    }
}

public struct ModelDescriptor: Codable, Sendable, Hashable {
    public var provider: String
    public var model: String
    public var capabilities: ProviderCapabilities
    public var pricing: Pricing?
    public var imageLimits: ImageLimits
    /// Data leaves the machine when false.
    public var isLocal: Bool
    public var notes: String

    public init(provider: String, model: String, capabilities: ProviderCapabilities, pricing: Pricing?,
                imageLimits: ImageLimits, isLocal: Bool, notes: String = "") {
        self.provider = provider
        self.model = model
        self.capabilities = capabilities
        self.pricing = pricing
        self.imageLimits = imageLimits
        self.isLocal = isLocal
        self.notes = notes
    }
}

public enum ProviderError: Error, Sendable, CustomStringConvertible {
    case missingCredentials(String)
    case http(status: Int, body: String)
    case invalidResponse(String)
    case refusal(String)
    case unsupported(String)
    case timeout
    case budgetExceeded

    public var description: String {
        switch self {
        case .missingCredentials(let p): return "no API key configured for \(p)"
        case .http(let s, let b): return "HTTP \(s): \(b.prefix(400))"
        case .invalidResponse(let m): return "invalid response: \(m)"
        case .refusal(let m): return "model refused: \(m)"
        case .unsupported(let m): return "unsupported: \(m)"
        case .timeout: return "timed out"
        case .budgetExceeded: return "budget exceeded"
        }
    }
}

// MARK: - Native computer-use sessions (pixel-space actions)

/// Scoped to one inference, through the guarded session. Only completed tool
/// blocks may enter the orchestrator. No partial JSON is an executable action.
enum CompletedTool {
    @TaskLocal static var receive: (@Sendable (ComputerCall) async throws -> Void)?
}

/// Provider-normalized computer action. Coordinates are in the *image space* of the screenshot the
/// model saw; the orchestrator maps them to global points via `ImageSpace`.
public enum ComputerAction: Sendable, Hashable {
    case screenshot
    case zoom(region: CGRect)
    case click(at: CGPoint?, button: MouseButton, count: Int, modifiers: [KeyModifier])
    case move(to: CGPoint)
    case drag(path: [CGPoint], modifiers: [KeyModifier])
    case mouseDown
    case mouseUp
    case scroll(at: CGPoint?, dx: Int, dy: Int, modifiers: [KeyModifier])
    case type(String)
    case key(KeyCombo, repeatCount: Int)
    case holdKey(KeyCombo, seconds: Double)
    case wait(seconds: Double)
    case cursorPosition
    case unsupported(name: String)
}

public struct ComputerCall: Sendable, Hashable {
    public var id: String
    public var action: ComputerAction
    public init(id: String, action: ComputerAction) {
        self.id = id
        self.action = action
    }
}

public struct ComputerCallResult: Sendable, Hashable {
    public enum Status: Sendable, Hashable { case ok, error(String), notExecuted }
    public var callID: String
    public var status: Status
    public var image: EncodedImage?
    public var text: String?

    public init(callID: String, status: Status, image: EncodedImage? = nil, text: String? = nil) {
        self.callID = callID
        self.status = status
        self.image = image
        self.text = text
    }
}

public struct ComputerTurn: Sendable {
    public var calls: [ComputerCall]
    public var text: String
    /// Model ended its turn without requesting actions.
    public var finished: Bool
    public var stopReason: String?
    public var usage: ModelUsage
    public var latency: ModelLatency
    /// Provider safety checks that require explicit user acknowledgement before continuing.
    public var pendingSafetyChecks: [String]

    public init(calls: [ComputerCall], text: String, finished: Bool, stopReason: String?, usage: ModelUsage,
                latency: ModelLatency, pendingSafetyChecks: [String] = []) {
        self.calls = calls
        self.text = text
        self.finished = finished
        self.stopReason = stopReason
        self.usage = usage
        self.latency = latency
        self.pendingSafetyChecks = pendingSafetyChecks
    }
}

public protocol ComputerUseSession: AnyObject, Sendable {
    func start(task: String, screenshot: EncodedImage, context: String) async throws -> ComputerTurn
    func next(results: [ComputerCallResult], corrections: [String], acknowledgedSafetyChecks: [String]) async throws -> ComputerTurn
}

public protocol ComputerUseModel: Sendable {
    var descriptor: ModelDescriptor { get }
    func makeSession(system: String) -> any ComputerUseSession
}

// MARK: - Structured (text/semantic) models

public struct ChatMessage: Sendable, Hashable {
    public enum Role: String, Sendable, Hashable { case user, assistant }
    public var role: Role
    public var text: String
    public var images: [EncodedImage]

    public init(role: Role, text: String, images: [EncodedImage] = []) {
        self.role = role
        self.text = text
        self.images = images
    }
}

public struct StructuredRequest: Sendable {
    public var system: String
    public var messages: [ChatMessage]
    public var schemaName: String
    public var schema: JSONValue
    public var maxTokens: Int
    /// Interactive fallback should surface quota errors without a provider retry loop.
    var interactiveFallback = false

    public init(system: String, messages: [ChatMessage], schemaName: String, schema: JSONValue, maxTokens: Int = 4096) {
        self.system = system
        self.messages = messages
        self.schemaName = schemaName
        self.schema = schema
        self.maxTokens = maxTokens
    }
}

public struct StructuredResponse: Sendable {
    public var value: JSONValue
    public var rawText: String
    public var usage: ModelUsage
    public var latency: ModelLatency

    public init(value: JSONValue, rawText: String, usage: ModelUsage, latency: ModelLatency) {
        self.value = value
        self.rawText = rawText
        self.usage = usage
        self.latency = latency
    }
}

public protocol StructuredModel: Sendable {
    var descriptor: ModelDescriptor { get }
    func generate(_ request: StructuredRequest) async throws -> StructuredResponse
}

// MARK: - Credentials

/// Read-only credential lookup. Implementations must never log values.
public protocol CredentialStore: Sendable {
    func apiKey(for provider: String) -> String?
}

public struct EnvironmentCredentialStore: CredentialStore {
    public static let variables: [String: String] = [
        "anthropic": "ANTHROPIC_API_KEY", "openai": "OPENAI_API_KEY", "gemini": "GEMINI_API_KEY", "openrouter": "OPENROUTER_API_KEY",
        "nvidia": "NVIDIA_API_KEY", "sarvam": "SARVAM_API_KEY",
    ]
    public init() {}
    public func apiKey(for provider: String) -> String? {
        guard let v = Self.variables[provider], let k = ProcessInfo.processInfo.environment[v], !k.isEmpty else { return nil }
        return k
    }
}

public struct ChainedCredentialStore: CredentialStore {
    public var stores: [any CredentialStore]
    public init(_ stores: [any CredentialStore]) { self.stores = stores }
    public func apiKey(for provider: String) -> String? {
        for s in stores { if let k = s.apiKey(for: provider) { return k } }
        return nil
    }
}

public struct StaticCredentialStore: CredentialStore {
    let keys: [String: String]
    public init(_ keys: [String: String]) { self.keys = keys }
    public func apiKey(for provider: String) -> String? { keys[provider] }
}

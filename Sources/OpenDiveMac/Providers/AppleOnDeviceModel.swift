import Foundation
import FoundationModels
import OpenDiveCore

/// Apple's on-device foundation model as a structured-output provider. Runs entirely on this Mac
/// (no network, no cost). OpenDive's JSON schemas are converted to `DynamicGenerationSchema`s so
/// output is constrained by guided generation rather than parsed from free text.
public struct AppleOnDeviceModel: StructuredModel {
    public init() {}

    public static var availability: (available: Bool, reason: String) {
        switch SystemLanguageModel.default.availability {
        case .available: return (true, "available")
        case .unavailable(let r):
            switch r {
            case .deviceNotEligible: return (false, "this Mac is not eligible for Apple Intelligence")
            case .appleIntelligenceNotEnabled: return (false, "Apple Intelligence is turned off in System Settings")
            case .modelNotReady: return (false, "the on-device model is still downloading")
            @unknown default: return (false, "unavailable")
            }
        }
    }

    public var descriptor: ModelDescriptor {
        var c = ProviderCapabilities()
        c.structuredOutput = true
        c.localExecution = true
        return ModelDescriptor(provider: "apple", model: "system", capabilities: c, pricing: Pricing(inputPerMTok: 0, outputPerMTok: 0),
                               imageLimits: .generic, isLocal: true, notes: "Apple Intelligence on-device model")
    }

    public func generate(_ request: StructuredRequest) async throws -> StructuredResponse {
        let (ok, reason) = Self.availability
        guard ok else { throw ProviderError.unsupported("Apple on-device model: \(reason)") }
        let clock = SystemMonotonicClock()
        let t0 = clock.nowNs()
        var deps: [DynamicGenerationSchema] = []
        let root = Self.convert(request.schema, name: request.schemaName, deps: &deps)
        let schema = try GenerationSchema(root: root, dependencies: deps)
        let session = LanguageModelSession(instructions: request.system)
        let prompt = request.messages.map { "\($0.role == .user ? "" : "Previously you answered: ")\($0.text)" }.joined(separator: "\n\n")
        let options = GenerationOptions(maximumResponseTokens: request.maxTokens)
        let response = try await session.respond(to: prompt, schema: schema, includeSchemaInPrompt: true, options: options)
        let json = response.content.jsonString
        let value = try JSONValue.parse(json)
        return StructuredResponse(value: value, rawText: json, usage: ModelUsage(costUSD: 0), latency: ModelLatency(totalMs: clock.nowNs().msSince(t0)))
    }

    /// JSON Schema (the subset OpenDive uses) → DynamicGenerationSchema.
    static func convert(_ s: JSONValue, name: String, deps: inout [DynamicGenerationSchema]) -> DynamicGenerationSchema {
        let types: [String] = s["type"]?.stringValue.map { [$0] } ?? s["type"]?.arrayValue?.compactMap(\.stringValue) ?? ["string"]
        let primary = types.first { $0 != "null" } ?? "string"
        if let e = s["enum"]?.arrayValue?.compactMap(\.stringValue) { return DynamicGenerationSchema(name: name, anyOf: e) }
        switch primary {
        case "object":
            let props = s["properties"]?.objectValue ?? [:]
            let required = Set(s["required"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            let ordered = (s["required"]?.arrayValue?.compactMap(\.stringValue) ?? []) + props.keys.sorted().filter { !required.contains($0) }
            let properties = ordered.compactMap { k -> DynamicGenerationSchema.Property? in
                guard let p = props[k] else { return nil }
                let nullable = (p["type"]?.arrayValue?.contains(.string("null")) ?? false) || !required.contains(k)
                return DynamicGenerationSchema.Property(name: k, description: p["description"]?.stringValue,
                                                        schema: convert(p, name: "\(name)_\(k)", deps: &deps), isOptional: nullable)
            }
            return DynamicGenerationSchema(name: name, description: s["description"]?.stringValue, properties: properties)
        case "array":
            let item = convert(s["items"] ?? ["type": "string"], name: "\(name)_item", deps: &deps)
            return DynamicGenerationSchema(arrayOf: item)
        case "integer": return DynamicGenerationSchema(type: Int.self)
        case "number": return DynamicGenerationSchema(type: Double.self)
        case "boolean": return DynamicGenerationSchema(type: Bool.self)
        default: return DynamicGenerationSchema(type: String.self)
        }
    }
}

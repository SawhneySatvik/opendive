import Foundation

public struct ModelRef: Codable, Sendable, Hashable, CustomStringConvertible {
    public var provider: String
    public var model: String
    public init(provider: String, model: String) { self.provider = provider; self.model = model }
    public var description: String { "\(provider)/\(model)" }
}

public enum ModelRole: String, Codable, Sendable, CaseIterable, Identifiable {
    case computerUse, semantic, planner, localVision
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .computerUse: return "Computer use"
        case .semantic: return "Semantic actions"
        case .planner: return "Planner"
        case .localVision: return "Local vision"
        }
    }
    public var help: String {
        switch self {
        case .computerUse: return "A native computer-use model that sees screenshots and acts with coordinates (Claude or OpenAI)."
        case .semantic: return "Any model with structured output. Reads the accessibility tree and names elements to act on."
        case .planner: return "Breaks multi-step tasks into short steps. Can be a small, fast model."
        case .localVision: return "A vision-capable model on a local server (e.g. Ollama) for apps without accessibility."
        }
    }
}

extension ModelRef {
    public static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 256 && !SecretHeuristics.containsSecret(id) &&
            !id.unicodeScalars.contains { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }
    }
}

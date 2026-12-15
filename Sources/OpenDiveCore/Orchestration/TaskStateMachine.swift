import Foundation

/// Explicit task lifecycle. Transitions not listed in `allowed` are programming errors and are
/// rejected (and logged) rather than silently applied.
public enum TaskPhase: String, Codable, Sendable, Hashable, CaseIterable {
    case idle, listening, planning, observing, grounding, validating, executing, verifying
    case waiting, recovering, paused, cancelled, completed, failed

    public var isTerminal: Bool { self == .cancelled || self == .completed || self == .failed }

    /// Phases in which the agent may be holding or emitting input events.
    public var isActive: Bool {
        switch self {
        case .planning, .observing, .grounding, .validating, .executing, .verifying, .recovering: return true
        default: return false
        }
    }
}

public struct TaskStateMachine: Sendable {
    public private(set) var phase: TaskPhase = .idle
    public private(set) var history: [(phase: TaskPhase, atNs: UInt64)] = []

    private static let working: Set<TaskPhase> = [.planning, .observing, .grounding, .validating, .executing, .verifying, .recovering, .waiting]

    public static func allowed(from: TaskPhase, to: TaskPhase) -> Bool {
        if from.isTerminal { return false }
        // Stop and failure are always reachable from any live phase.
        if to == .cancelled || to == .failed { return true }
        switch (from, to) {
        case (.idle, .listening), (.idle, .planning), (.idle, .observing): return true
        case (.listening, .planning), (.listening, .observing), (.listening, .idle): return true
        case (.paused, _): return to == .observing || to == .planning  // resume always re-observes or replans first
        case (_, .paused): return working.contains(from) || from == .listening
        case (_, .completed): return working.contains(from)
        case (let f, let t) where working.contains(f) && working.contains(t): return true
        default: return false
        }
    }

    public init() {}

    @discardableResult
    public mutating func transition(to next: TaskPhase, atNs: UInt64) -> Bool {
        guard Self.allowed(from: phase, to: next) else { return false }
        phase = next
        history.append((next, atNs))
        return true
    }
}

import Foundation

public enum InteractionMode: String, Codable, Sendable, Hashable, CaseIterable {
    /// Guide with annotations only; never synthesizes input.
    case assist
    /// Act collaboratively; user can intervene at any moment; consequential actions confirmed.
    case copilot
    /// Complete explicitly authorized, bounded tasks with minimal intervention.
    case autonomous
    /// Copilot semantics plus full telemetry and experiment controls.
    case research

    public var allowsInput: Bool { self != .assist }
}

public enum TaskOutcome: String, Codable, Sendable { case completed, failed, cancelled }

/// Structured, timestamped events forming the task timeline (research inspector, SQLite traces).
/// Events never contain raw screen pixels or audio. Text fields that may originate from the
/// screen are marked `untrusted` by the producer and redacted in default (non-research) storage.
public enum AgentEventKind: Codable, Sendable {
    case taskStarted(instruction: String, mode: InteractionMode, architecture: String)
    case phase(from: TaskPhase, to: TaskPhase)
    case observation(version: UInt64, elements: Int, ocrSpans: Int, coverage: Double, latencyMs: Double, sources: [String])
    case routing(RoutingDecision)
    case frameSkipped
    case invalidModelReply
    case modelRequest(provider: String, model: String, images: Int, inputChars: Int)
    case modelResponse(provider: String, model: String, latencyMs: Double, firstTokenMs: Double?, inputTokens: Int,
                       outputTokens: Int, cachedTokens: Int, costUSD: Double, proposals: Int, stopReason: String?)
    case proposal(ActionProposal)
    case policy(actionID: UUID, decision: String, risk: RiskLevel, reasons: [String], latencyUs: Double)
    case confirmationRequested(actionID: UUID, summary: String)
    case confirmationResolved(actionID: UUID, approved: Bool, waitedMs: Double)
    case executed(actionID: UUID, kind: String, status: String, latencyMs: Double, semantic: Bool)
    case verification(actionID: UUID?, result: ConditionResult, settleMs: Double, detail: String)
    case recovery(reason: String, attempt: Int)
    case userIntervention(kind: String)
    case userCorrection(text: String)
    case transcript(text: String, isFinal: Bool)
    case cancellation(reason: String, propagationUs: Double)
    case message(String)
    case error(String)
    case taskFinished(outcome: TaskOutcome, durationMs: Double, actions: Int, modelCalls: Int, costUSD: Double, summary: String)
}

public struct AgentEvent: Codable, Sendable {
    public var timestampNs: UInt64
    public var sessionID: UUID
    public var taskID: UUID?
    public var kind: AgentEventKind

    public init(timestampNs: UInt64, sessionID: UUID, taskID: UUID?, kind: AgentEventKind) {
        self.timestampNs = timestampNs
        self.sessionID = sessionID
        self.taskID = taskID
        self.kind = kind
    }

    public var kindName: String {
        switch kind {
        case .taskStarted: return "task_started"
        case .phase: return "phase"
        case .observation: return "observation"
        case .routing: return "routing"
        case .frameSkipped: return "frame_skipped"
        case .invalidModelReply: return "invalid_model_reply"
        case .modelRequest: return "model_request"
        case .modelResponse: return "model_response"
        case .proposal: return "proposal"
        case .policy: return "policy"
        case .confirmationRequested: return "confirmation_requested"
        case .confirmationResolved: return "confirmation_resolved"
        case .executed: return "executed"
        case .verification: return "verification"
        case .recovery: return "recovery"
        case .userIntervention: return "user_intervention"
        case .userCorrection: return "user_correction"
        case .transcript: return "transcript"
        case .cancellation: return "cancellation"
        case .message: return "message"
        case .error: return "error"
        case .taskFinished: return "task_finished"
        }
    }
}

/// Fan-out event bus. Subscribers receive events through bounded buffers (newest kept) so a slow
/// UI can never apply backpressure to the agent.
public final class EventBus: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<AgentEvent>.Continuation] = [:]
    private var sinks: [@Sendable (AgentEvent) -> Void] = []

    public init() {}

    public func subscribe(bufferSize: Int = 512) -> AsyncStream<AgentEvent> {
        let id = UUID()
        let (stream, cont) = AsyncStream<AgentEvent>.makeStream(bufferingPolicy: .bufferingNewest(bufferSize))
        cont.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { _ = self.continuations.removeValue(forKey: id) }
        }
        lock.withLock { continuations[id] = cont }
        return stream
    }

    /// Synchronous sink (e.g. trace store). Must be fast and non-blocking.
    public func addSink(_ sink: @escaping @Sendable (AgentEvent) -> Void) {
        lock.withLock { sinks.append(sink) }
    }

    public func publish(_ e: AgentEvent) {
        let (conts, ss) = lock.withLock { (Array(continuations.values), sinks) }
        for c in conts { c.yield(e) }
        for s in ss { s(e) }
    }
}

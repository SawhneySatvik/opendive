import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct ObservationOptions: Sendable, Hashable {
    public var includeAccessibility = true
    public var includeOCR = false
    public var maxElements = 800
    public var timeBudgetMs: Double = 250
    public init() {}

    public static let semantic = ObservationOptions()
    public static var withOCR: ObservationOptions { var o = ObservationOptions(); o.includeOCR = true; return o }
}

/// Perception surface used by the orchestrator. Implemented by the macOS perception engine
/// (ScreenCaptureKit + Accessibility + Vision) and by the deterministic simulator.
public protocol DesktopObserver: Sendable {
    /// Fresh, versioned observation of the desktop.
    func observe(_ options: ObservationOptions) async throws -> DesktopState
    /// Encoded screenshot sized for a model. `region` (global points) produces a high-resolution crop.
    func screenshot(limits: ImageLimits, preferredLongEdge: Int?, region: CGRect?) async throws -> EncodedImage
    /// Waits until the screen settles after `sinceNs` (change-driven), or returns immediately if unsupported.
    func waitForSettle(sinceNs: UInt64, policy: SettlePolicy) async -> SettleStatus
    /// Whether pixels inside `rect` (global points) changed since `sinceNs`; nil when unknown.
    func regionChanged(_ rect: CGRect, sinceNs: UInt64) async -> Bool?
    /// Positive evidence of a change at the action target during execution.
    /// An unknown region is not evidence. A nil target requires a known global change.
    func observedMutation(at target: CGRect?, during interval: ClosedRange<UInt64>, minMagnitude: Double) async -> Bool
    /// Application names the agent may open by name.
    func knownApps() async -> [String]
}

public extension DesktopObserver {
    func observedMutation(at target: CGRect?, during interval: ClosedRange<UInt64>, minMagnitude: Double) async -> Bool { false }
}

public struct BackendReport: Sendable, Hashable {
    /// True when executed through a semantic (accessibility) action instead of synthesized input.
    public var semantic: Bool
    public var detail: String
    public init(semantic: Bool, detail: String) {
        self.semantic = semantic
        self.detail = detail
    }
}

public struct CursorMotion: Codable, Sendable, Hashable {
    public enum Speed: String, Codable, Sendable, CaseIterable { case instant, fast, balanced, deliberate }
    public var speed: Speed
    public init(speed: Speed = .fast) { self.speed = speed }

    /// Duration of the visible cursor glide before a pointer action.
    public var glideMs: Double {
        switch speed {
        case .instant: return 0
        case .fast: return 90
        case .balanced: return 220
        case .deliberate: return 480
        }
    }
}

/// Executes authorized actions. Implementations must call `gate.check()` before every primitive
/// event so that a stop lands between events, not after a whole batch.
public protocol ActionBackend: Sendable {
    func execute(_ action: AuthorizedAction, gate: ExecutionGate, cursor: CursorMotion) async throws -> BackendReport
}

public struct ConfirmationRequest: Sendable, Hashable {
    public var actionID: UUID
    public var summary: String
    public var risk: RiskLevel
    public var reasons: [String]
    public var target: CGRect?
    public var timeoutSeconds: Double
}

/// UI hooks (floating panel, overlays). The headless implementation is used by the CLI and tests.
public protocol InteractionSurface: Sendable {
    func requestConfirmation(_ r: ConfirmationRequest) async -> Bool
    func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async
    func annotate(_ a: Annotation) async
    func clearAnnotations() async
    func status(_ text: String, phase: TaskPhase) async
}

public struct HeadlessSurface: InteractionSurface {
    public enum ConfirmPolicy: String, Sendable { case approve, deny }
    public var confirmPolicy: ConfirmPolicy
    public init(confirmPolicy: ConfirmPolicy = .deny) { self.confirmPolicy = confirmPolicy }
    public func requestConfirmation(_ r: ConfirmationRequest) async -> Bool { confirmPolicy == .approve }
    public func willExecute(_ p: ActionProposal, at point: CGPoint?, glideMs: Double) async {}
    public func annotate(_ a: Annotation) async {}
    public func clearAnnotations() async {}
    public func status(_ text: String, phase: TaskPhase) async {}
}

public struct TaskSpec: Sendable, Hashable {
    public var id: UUID
    public var instruction: String
    public var successCriteria: [Condition]
    public var maxSteps: Int

    public init(id: UUID = UUID(), instruction: String, successCriteria: [Condition] = [], maxSteps: Int = 25) {
        self.id = id
        self.instruction = instruction
        self.successCriteria = successCriteria
        self.maxSteps = maxSteps
    }
}

public struct HistoryEntry: Sendable, Hashable {
    public var step: Int
    public var description: String
    public var status: String
}

public struct ModelCallRecord: Sendable, Hashable {
    public var provider: String
    public var model: String
    public var usage: ModelUsage
    public var latency: ModelLatency
    public var route: ExecutionRoute?
}

public struct StrategyInput: Sendable {
    public var state: DesktopState
    public var outcomes: [ActionOutcome]
    public var corrections: [String]
    public var history: [HistoryEntry]
    public var stepIndex: Int
    /// Free-text notes from the orchestrator (verification failures, loop warnings, dialogs).
    public var notes: [String]
    var actionLimit = 6
    /// Only rules and adaptive mode consume this suggestion. Every strategy is checked on execution.
    var editStep: StrategyStep? = nil
    var editReason: String? = nil
    var signupStep: StrategyStep? = nil
    /// Local rules suggestion. Model-only routes receive only the scoped observation in notes.
    var transferStep: StrategyStep? = nil
}

public enum StrategyStep: Sendable {
    case act([ProposedAction], note: String)
    case done(summary: String)
    case ask(question: String)
    case fail(reason: String)
}

public struct StrategyContext: Sendable {
    public var task: TaskSpec
    public var observer: any DesktopObserver
    public var mode: InteractionMode
    public var events: @Sendable (AgentEventKind) async -> Void
    public var modelCall: @Sendable (ModelCallRecord) async -> Void
    var streamAction: (@Sendable (ProposedAction) async throws -> Void)? = nil
}

/// An intelligence architecture (A–E). Strategies propose; the orchestrator validates, executes,
/// verifies and reports back.
public protocol AgentStrategy: AnyObject, Sendable {
    var name: String { get }
    func begin(_ context: StrategyContext) async throws
    func next(_ input: StrategyInput) async throws -> StrategyStep
}

/// Error raised by platform integrations (capture, accessibility, input synthesis, audio).
public struct PlatformError: Error, CustomStringConvertible, Sendable, Hashable {
    public var description: String
    public init(_ description: String) { self.description = description }
}

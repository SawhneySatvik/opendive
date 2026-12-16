import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Session-scoped grant of execution authority. Created from explicit user choices; nothing in
/// model output or screen content can modify it.
public struct SessionGrant: Codable, Sendable, Hashable {
    public var mode: InteractionMode
    /// Bundle IDs (or app names) the agent may act in. Empty = only the app that was frontmost
    /// when the task started (captured by the orchestrator).
    public var allowedApps: Set<String>
    public var restrictedPID: Int32?
    public var allowShellApps: Bool
    public var allowSensitiveApps: Bool
    /// Risk at or above which a human confirmation is mandatory.
    public var confirmationThreshold: RiskLevel
    public var maxActionsPerTask: Int
    public var maxActionsPerSecond: Double
    public var maxModelCallsPerTask: Int
    public var spendLimitUSD: Double
    public var maxTypedCharacters: Int
    public var expiresAtNs: UInt64?

    public init(mode: InteractionMode = .copilot, allowedApps: Set<String> = [], allowShellApps: Bool = false,
                allowSensitiveApps: Bool = false, confirmationThreshold: RiskLevel = .high, maxActionsPerTask: Int = 60,
                maxActionsPerSecond: Double = 20, maxModelCallsPerTask: Int = 40, spendLimitUSD: Double = 1.0,
                maxTypedCharacters: Int = 4000, expiresAtNs: UInt64? = nil) {
        self.mode = mode
        self.allowedApps = allowedApps
        self.allowShellApps = allowShellApps
        self.allowSensitiveApps = allowSensitiveApps
        self.confirmationThreshold = confirmationThreshold
        self.maxActionsPerTask = maxActionsPerTask
        self.maxActionsPerSecond = maxActionsPerSecond
        self.maxModelCallsPerTask = maxModelCallsPerTask
        self.spendLimitUSD = spendLimitUSD
        self.maxTypedCharacters = maxTypedCharacters
        self.expiresAtNs = expiresAtNs
    }

    public func permitsApp(_ app: AppIdentity?) -> Bool {
        guard let app else { return false }
        if allowedApps.contains("*") { return true }
        return allowedApps.contains { app.matches($0) }
    }

    public func permitsAppName(_ query: String) -> Bool {
        if allowedApps.contains("*") { return true }
        return allowedApps.contains { $0.caseInsensitiveCompare(query) == .orderedSame }
    }
}

/// Capability token: the only input `GatedExecutor` accepts. Constructible solely by the policy
/// engine (file-private initializer), so every executed action has passed policy.
public struct AuthorizedAction: Sendable, Hashable {
    public let proposal: ActionProposal
    public let risk: RiskLevel
    public let decisionID: UUID
    public let confirmedByUser: Bool

    fileprivate init(proposal: ActionProposal, risk: RiskLevel, confirmedByUser: Bool) {
        self.proposal = proposal
        self.risk = risk
        self.decisionID = UUID()
        self.confirmedByUser = confirmedByUser
    }
}

public enum PolicyDecision: Sendable, Hashable {
    case allow(AuthorizedAction)
    case requireConfirmation(RiskAssessment)
    case deny(reason: String, risk: RiskLevel)

    public var label: String {
        switch self {
        case .allow: return "allow"
        case .requireConfirmation: return "confirm"
        case .deny: return "deny"
        }
    }
}

/// Token bucket rate limiter with an injected clock.
public struct RateLimiter: Sendable {
    public let ratePerSecond: Double
    public let burst: Double
    private var tokens: Double
    private var lastNs: UInt64?

    public init(ratePerSecond: Double, burst: Double) {
        self.ratePerSecond = ratePerSecond
        self.burst = burst
        self.tokens = burst
    }

    public mutating func tryAcquire(nowNs: UInt64) -> Bool {
        if let l = lastNs { tokens = min(burst, tokens + Double(nowNs &- l) / 1e9 * ratePerSecond) }
        lastNs = nowNs
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

/// Per-task usage counters checked by the policy engine.
public struct TaskBudget: Sendable, Hashable {
    public var actionsExecuted = 0
    public var modelCalls = 0
    public var costUSD = 0.0
    public var typedCharacters = 0
    public init() {}
}

public struct PolicyContext: Sendable {
    public var grant: SessionGrant
    public var currentGeneration: UInt64
    public var authorityActive: Bool
    public var currentState: DesktopState
    public var budget: TaskBudget
    /// Action IDs the user explicitly confirmed for this task (one-shot).
    public var confirmedActionIDs: Set<UUID>
    /// Untrusted screen text flagged as attempted instruction injection in this task.
    public var injectionSignals: [String]
    public var nowNs: UInt64

    public init(grant: SessionGrant, currentGeneration: UInt64, authorityActive: Bool, currentState: DesktopState,
                budget: TaskBudget = TaskBudget(), confirmedActionIDs: Set<UUID> = [], injectionSignals: [String] = [],
                nowNs: UInt64) {
        self.grant = grant
        self.currentGeneration = currentGeneration
        self.authorityActive = authorityActive
        self.currentState = currentState
        self.budget = budget
        self.confirmedActionIDs = confirmedActionIDs
        self.injectionSignals = injectionSignals
        self.nowNs = nowNs
    }
}

/// Local, deterministic policy engine. Runs in microseconds on the critical path before every
/// action (analogue of Skydive's synchronous first-tier safeguard; the human confirmation is the
/// second tier). It never consults model output for permission decisions.
public struct PolicyEngine: Sendable {
    public var rateLimiter: RateLimiter

    public init(grant: SessionGrant) {
        rateLimiter = RateLimiter(ratePerSecond: grant.maxActionsPerSecond, burst: max(grant.maxActionsPerSecond, 1))
    }

    public mutating func evaluate(_ p: ActionProposal, context c: PolicyContext) -> PolicyDecision {
        // 1. Authority and freshness.
        guard c.authorityActive else { return .deny(reason: "execution authority revoked (stopped or paused)", risk: .none) }
        guard p.generation == c.currentGeneration else {
            return .deny(reason: "stale generation \(p.generation) ≠ \(c.currentGeneration) (cancelled or superseded)", risk: .none)
        }
        if let exp = c.grant.expiresAtNs, c.nowNs > exp { return .deny(reason: "session grant expired", risk: .none) }

        let assessment = RiskClassifier.classify(p, state: c.currentState)

        // 2. Mode.
        if !c.grant.mode.allowsInput && !(p.kind.isReadOnly || p.kind.isOverlayOnly) {
            return .deny(reason: "assist mode: input synthesis disabled", risk: assessment.level)
        }
        if p.kind.isReadOnly { return .allow(AuthorizedAction(proposal: p, risk: assessment.level, confirmedByUser: false)) }

        // 3. Input validation.
        if let reason = validateInput(p, state: c.currentState, grant: c.grant, budget: c.budget) {
            return .deny(reason: reason, risk: assessment.level)
        }

        // 4. Scope: the agent may only act inside apps the user authorized. Screen content cannot
        //    widen this set (prompt-injection resistance).
        if let pid = c.grant.restrictedPID {
            guard c.currentState.frontmostApp?.pid == pid else { return .deny(reason: "Harness lost focus", risk: .blocked) }
            if case .activateApp = p.kind { return .deny(reason: "Harness cannot switch apps", risk: .blocked) }
        }
        if case .activateApp(let name) = p.kind {
            if !c.grant.permitsAppName(name) { return .deny(reason: "app \"\(name)\" is not in this session's allowlist", risk: assessment.level) }
        } else if !c.grant.permitsApp(p.targetApp ?? c.currentState.frontmostApp) {
            let n = (p.targetApp ?? c.currentState.frontmostApp).map { $0.bundleID ?? $0.name } ?? "unknown"
            return .deny(reason: "frontmost app \(n) is not in this session's allowlist", risk: assessment.level)
        }
        let bundle = (p.targetApp ?? c.currentState.frontmostApp)?.bundleID ?? ""
        if RiskClassifier.shellApps.contains(bundle), !c.grant.allowShellApps, !p.kind.isReadOnly {
            return .deny(reason: "shell applications are not an agent capability by default", risk: .blocked)
        }

        // 5. Budgets and rate limits.
        if c.budget.actionsExecuted >= c.grant.maxActionsPerTask { return .deny(reason: "action budget exhausted (\(c.grant.maxActionsPerTask))", risk: assessment.level) }
        if c.budget.costUSD >= c.grant.spendLimitUSD { return .deny(reason: "spend limit reached ($\(c.grant.spendLimitUSD))", risk: assessment.level) }
        if !rateLimiter.tryAcquire(nowNs: c.nowNs) { return .deny(reason: "rate limit (\(c.grant.maxActionsPerSecond)/s)", risk: assessment.level) }

        // 6. Risk.
        var level = assessment.level
        var a = assessment
        if level == .blocked {
            let overridable = c.grant.allowSensitiveApps && a.reasons.allSatisfy { $0.contains("credential manager") }
            if !overridable { return .deny(reason: a.reasons.joined(separator: "; "), risk: .blocked) }
            level = .high
        }
        if !c.injectionSignals.isEmpty && level >= .medium {
            a.raise(.high, "screen contains instruction-like text (\(c.injectionSignals.prefix(3).joined(separator: ", ")))")
            level = .high
        }
        if level >= min(c.grant.confirmationThreshold, .high) && !c.confirmedActionIDs.contains(p.id) {
            a.level = level
            return .requireConfirmation(a)
        }
        return .allow(AuthorizedAction(proposal: p, risk: level, confirmedByUser: c.confirmedActionIDs.contains(p.id)))
    }

    func validateInput(_ p: ActionProposal, state: DesktopState, grant: SessionGrant, budget: TaskBudget) -> String? {
        let bounds = CoordinateConversion.desktopBounds(state.displays)
        func onScreen(_ pt: CGPoint) -> Bool { bounds.isNull || bounds.contains(pt) }
        if let pt = p.target.point, case .point = p.target, !onScreen(pt) { return "coordinate \(pt) is off-screen" }
        switch p.kind {
        case .typeText(let t):
            if t.isEmpty { return "empty text" }
            if t.count > 2000 { return "text too long (\(t.count) > 2000)" }
            if budget.typedCharacters + t.count > grant.maxTypedCharacters { return "typed-character budget exceeded" }
            if t.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\n" && $0 != "\t" }) { return "control characters in text" }
        case .setValue(let t):
            if t.count > 10_000 { return "value too long" }
            guard case .element = p.target else { return "semantic action requires an element target" }
        case .keyPress(let k, let n):
            if !k.isValid { return "unknown key \(k)" }
            if n < 1 || n > 100 { return "repeat count \(n) out of range" }
        case .holdKey(let k, let s):
            if !k.isValid { return "unknown key \(k)" }
            if s <= 0 || s > 10 { return "hold duration out of range" }
        case .scroll(let dx, let dy, _):
            if abs(dx) > 50 || abs(dy) > 50 { return "scroll amount out of range" }
        case .wait(let s):
            if s < 0 || s > 30 { return "wait out of range" }
        case .drag(let to, _):
            if !onScreen(to) { return "drag destination off-screen" }
        case .click(_, let n, _):
            if n < 1 || n > 3 { return "click count out of range" }
        case .press, .focus:
            guard case .element = p.target else { return "semantic action requires an element target" }
        default: break
        }
        return nil
    }
}

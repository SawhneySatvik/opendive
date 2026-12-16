import Foundation

/// Builds the agent strategy for an architecture from the available models, falling back to
/// rules when a required model is missing (and saying so).
public enum StrategyFactory {
    public struct Built: @unchecked Sendable {
        public var strategy: any AgentStrategy
        public var architecture: Architecture
        public var notes: [String]
    }

    public static func make(_ requested: Architecture, suite: ModelSuite, settings: OpenDiveSettings, remainingBudgetUSD: Double,
                            reviewedPlan: Bool = false) -> Built {
        let ex = settings.execution
        func semanticAgent() -> StructuredAgentStrategy? {
            suite.semantic.map { StructuredAgentStrategy(model: $0, mode: .semantic, route: $0.descriptor.isLocal ? .semanticLocal : .semanticRemote, compact: ex.compactActions) }
        }
        func cuAgent() -> ComputerUseStrategy? {
            suite.computerUse.map {
                var o = ComputerUseOptions()
                o.autoAttachFrame = ex.autoAttachFrame
                o.preferredLongEdge = ex.screenshotLongEdge
                return ComputerUseStrategy(model: $0, options: o)
            }
        }
        let fallback = { (why: String) -> Built in
            Built(strategy: DeterministicStrategy(), architecture: .deterministic, notes: [why + " — using rules only."])
        }
        switch reviewedPlan ? .deterministic : requested {
        case .deterministic:
            return Built(strategy: DeterministicStrategy(reviewed: reviewedPlan || settings.safety.previewForms), architecture: .deterministic, notes: [])
        case .semantic:
            guard let s = semanticAgent() else { return fallback("No semantic model is available") }
            return Built(strategy: s, architecture: .semantic, notes: [])
        case .computerUse:
            guard let c = cuAgent() else { return fallback("No computer-use model is available") }
            return Built(strategy: c, architecture: .computerUse, notes: [])
        case .plannerExecutor:
            guard let planner = suite.planner ?? suite.semantic else { return fallback("No planner model is available") }
            return Built(strategy: PlannerExecutorStrategy(planner: planner, executor: semanticAgent()), architecture: .plannerExecutor, notes: [])
        case .adaptive:
            var routes: [ExecutionRoute: any AgentStrategy] = [:]
            if let s = semanticAgent() { routes[s.route] = s }
            if let v = suite.localVision { routes[.visualLocal] = StructuredAgentStrategy(model: v, mode: .visual, route: .visualLocal) }
            if let c = cuAgent() { routes[.visualRemote] = c }
            var cfg = RouterConfig()
            cfg.msPerUSD = ex.msPerUSD
            let profiles = ProviderFactory.routeProfiles(suite, unknownPriceEstimateUSD: settings.budget.unknownPriceEstimateUSD)
            let router = AdaptiveRouter(profiles: profiles, config: cfg)
            let notes = routes.isEmpty ? ["No models are available — the adaptive router can only use rules."] : []
            return Built(strategy: AdaptiveStrategy(router: router, strategies: routes, localOnly: settings.privacy.localOnly,
                                                    budgetUSD: remainingBudgetUSD),
                         architecture: .adaptive, notes: notes)
        }
    }

    public static func options(_ s: OpenDiveSettings) -> OrchestratorOptions {
        var o = OrchestratorOptions()
        o.maxBatchSize = max(1, s.execution.maxBatchSize)
        o.useSettleDetection = s.execution.settleDetection
        o.revalidateFreshness = s.execution.revalidateFreshness
        o.cursor = CursorMotion(speed: s.execution.cursorSpeed)
        o.confirmationTimeoutSeconds = s.safety.confirmationTimeoutSeconds
        o.userAnswerTimeoutSeconds = 120
        return o
    }

    public static func grant(_ s: OpenDiveSettings, mode: InteractionMode, target: ControlTarget) -> SessionGrant {
        SessionGrant(mode: mode,
                     allowedApps: target == .sandbox || s.safety.allowAllApps ? ["*"] : Set(s.safety.allowedApps),
                     allowShellApps: s.safety.allowShellApps,
                     confirmationThreshold: s.safety.confirmationThreshold,
                     maxActionsPerTask: s.safety.maxActionsPerTask,
                     spendLimitUSD: s.budget.perTaskUSD)
    }
}

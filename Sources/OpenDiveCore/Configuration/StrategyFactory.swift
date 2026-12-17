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
        func semanticAgent(_ models: ModelSuite, adaptive: Bool = false) -> StructuredAgentStrategy? {
            models.semantic.map { StructuredAgentStrategy(model: $0, mode: .semantic, route: $0.descriptor.isLocal ? .semanticLocal : .semanticRemote, compact: ex.compactActions, adaptive: adaptive) }
        }
        func cuAgent(_ models: ModelSuite) -> ComputerUseStrategy? {
            models.computerUse.map {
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
            guard let s = semanticAgent(suite) else { return fallback("No semantic model is available") }
            return Built(strategy: s, architecture: .semantic, notes: [])
        case .computerUse:
            guard let c = cuAgent(suite) else { return fallback("No computer-use model is available") }
            return Built(strategy: c, architecture: .computerUse, notes: [])
        case .plannerExecutor:
            guard let planner = suite.planner ?? suite.semantic else { return fallback("No planner model is available") }
            return Built(strategy: PlannerExecutorStrategy(planner: planner, executor: semanticAgent(suite)), architecture: .plannerExecutor, notes: [])
        case .adaptive:
            func options(_ models: ModelSuite) -> [TaskModelOption] {
                let profiles = ProviderFactory.routeProfiles(models, unknownPriceEstimateUSD: settings.budget.unknownPriceEstimateUSD)
                var result: [TaskModelOption] = []
                func add(_ role: ModelRole, _ route: ExecutionRoute, _ d: ModelDescriptor, _ strategy: any AgentStrategy) {
                    guard let profile = profiles.first(where: { $0.route == route }) else { return }
                    result.append(TaskModelOption(ref: ModelRef(provider: d.provider, model: d.model), role: role,
                                                  profile: profile, strategy: strategy, priceKnown: d.isLocal || d.pricing != nil))
                }
                if let s = semanticAgent(models, adaptive: true) { add(.semantic, s.route, s.model.descriptor, s) }
                if let v = models.localVision {
                    add(.localVision, .visualLocal, v.descriptor, StructuredAgentStrategy(model: v, mode: .visual, route: .visualLocal))
                }
                if let c = cuAgent(models), let d = models.computerUse?.descriptor { add(.computerUse, .visualRemote, d, c) }
                return result
            }
            let assigned = options(suite)
            var cfg = RouterConfig()
            cfg.msPerUSD = ex.msPerUSD
            let profiles = ProviderFactory.routeProfiles(suite, unknownPriceEstimateUSD: settings.budget.unknownPriceEstimateUSD)
            let router = AdaptiveRouter(profiles: profiles, config: cfg)
            let notes = assigned.isEmpty ? ["No models are available — the adaptive router can only use rules."] : []
            return Built(strategy: AdaptiveStrategy(router: router, assigned: assigned, alternatives: suite.alternatives.flatMap(options),
                                                    routing: settings.routing, localOnly: settings.privacy.localOnly, budgetUSD: remainingBudgetUSD),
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

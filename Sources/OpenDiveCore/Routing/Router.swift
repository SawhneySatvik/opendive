import Foundation
import Synchronization

/// How a step is resolved into actions.
public enum ExecutionRoute: String, Codable, Sendable, Hashable, CaseIterable {
    /// Rule-based intent parsing + accessibility matching. No model call.
    case deterministic
    /// Accessibility/OCR text state → local text model → element actions.
    case semanticLocal
    /// Accessibility/OCR text state → remote text model → element actions.
    case semanticRemote
    /// Screenshot (+ accessibility hints) → local vision model (OpenAI-compatible server) → actions.
    case visualLocal
    /// Screenshot → remote vision / native computer-use model → coordinate actions.
    case visualRemote
}

public struct RouteProfile: Codable, Sendable, Hashable {
    public var route: ExecutionRoute
    public var available: Bool
    public var isRemote: Bool
    public var requiresVision: Bool
    /// Prior latency estimate per step until measurements exist.
    public var priorLatencyMs: Double
    public var costPerStepUSD: Double
    /// Beta prior pseudo-counts for success probability.
    public var priorSuccesses: Double
    public var priorFailures: Double

    public init(route: ExecutionRoute, available: Bool, isRemote: Bool, requiresVision: Bool, priorLatencyMs: Double,
                costPerStepUSD: Double, priorSuccesses: Double, priorFailures: Double) {
        self.route = route
        self.available = available
        self.isRemote = isRemote
        self.requiresVision = requiresVision
        self.priorLatencyMs = priorLatencyMs
        self.costPerStepUSD = costPerStepUSD
        self.priorSuccesses = priorSuccesses
        self.priorFailures = priorFailures
    }
}

public struct RoutingFeatures: Codable, Sendable, Hashable {
    public var appBundle: String?
    /// Confidence of the deterministic intent parser for this step (0 when it could not parse).
    public var intentConfidence: Double
    public var semanticCoverage: Double
    public var elementCount: Int
    /// Rough number of sub-steps implied by the instruction.
    public var estimatedSteps: Int
    public var risk: RiskLevel
    public var localOnly: Bool
    public var remainingBudgetUSD: Double
    public var hardwareLoad: Double

    public init(appBundle: String? = nil, intentConfidence: Double = 0, semanticCoverage: Double = 0, elementCount: Int = 0,
                estimatedSteps: Int = 1, risk: RiskLevel = .low, localOnly: Bool = false, remainingBudgetUSD: Double = 1,
                hardwareLoad: Double = 0) {
        self.appBundle = appBundle
        self.intentConfidence = intentConfidence
        self.semanticCoverage = semanticCoverage
        self.elementCount = elementCount
        self.estimatedSteps = estimatedSteps
        self.risk = risk
        self.localOnly = localOnly
        self.remainingBudgetUSD = remainingBudgetUSD
        self.hardwareLoad = hardwareLoad
    }
}

public struct CandidateScore: Codable, Sendable, Hashable {
    public var route: ExecutionRoute
    public var feasible: Bool
    public var reasons: [String]
    public var pSuccess: Double
    public var latencyMs: Double
    public var expectedTimeMs: Double
    public var expectedCostUSD: Double
    public var objective: Double
}

public struct RoutingDecision: Codable, Sendable, Hashable {
    public var chosen: ExecutionRoute?
    public var candidates: [CandidateScore]
    public var features: RoutingFeatures
    public var explanation: String
    public var manualOverride: Bool
    public var decisionLatencyUs: Double
    public var family: TaskFamily? = nil
    public var model: ModelRef? = nil
}

public struct RouterConfig: Codable, Sendable, Hashable {
    /// Exchange rate between money and time in the objective: milliseconds per USD.
    /// Default: $0.01 ≙ 3 s (i.e. a user would wait 3 s to save one cent).
    public var msPerUSD: Double = 300_000
    /// Time lost when a step fails and must be detected and recovered.
    public var recoveryPenaltyMs: Double = 1500
    /// Minimum acceptable success probability by risk level.
    public var reliabilityFloor: [RiskLevel: Double] = [.none: 0.3, .low: 0.4, .medium: 0.55, .high: 0.7, .blocked: 1.01]
    public var minIntentConfidence: Double = 0.75
    public var minSemanticCoverage: Double = 0.3
    /// Thompson sampling instead of posterior means (exploration); off for controlled experiments.
    public var thompsonSampling: Bool = false
    public var seed: UInt64 = 42
    /// EWMA weight for latency/cost updates.
    public var ewmaAlpha: Double = 0.3

    public init() {}
}

public struct RouteStats: Codable, Sendable, Hashable {
    public var successes: Double = 0
    public var failures: Double = 0
    public var latencyEWMA: Double?
    public var costEWMA: Double?
    public var samples: Int = 0
}

/// Capability-, risk-, privacy- and cost-aware router for GUI steps.
///
/// Objective (lower is better) for route r with success probability p_r, step latency L_r and
/// step cost C_r, recovery penalty R, and money→time weight λ:
///
///     E[T_r] = L_r + (1 − p_r)·(R + T*_alt)        T*_alt = min_{k≠r} (L_k + (1−p_k)/p_k·(L_k + R))
///     E[C_r] = C_r + (1 − p_r)·C*_alt
///     J_r    = E[T_r] + λ·E[C_r]                     subject to p_r ≥ ρ(risk), privacy, capability, budget
///
/// i.e. it optimizes expected time and cost *to a successful step*, including escalation after a
/// failure, not per-request latency or token price alone.
public final class AdaptiveRouter: Sendable {
    private struct State {
        var profiles: [ExecutionRoute: RouteProfile]
        var stats: [String: RouteStats] = [:]
        var rng: SplitMix64
        var override: ExecutionRoute?

        func sample(_ route: ExecutionRoute, app: String?) -> RouteStats? {
            let scoped = stats[AdaptiveRouter.key(route, app)]
            return (scoped?.samples ?? 0) >= 3 ? scoped : stats[AdaptiveRouter.key(route, nil)]
        }
    }

    private let state: Mutex<State>
    public let config: RouterConfig

    public init(profiles: [RouteProfile], config: RouterConfig = RouterConfig()) {
        self.config = config
        state = Mutex(State(profiles: Dictionary(uniqueKeysWithValues: profiles.map { ($0.route, $0) }),
                            rng: SplitMix64(seed: config.seed)))
    }

    /// Forces a route for controlled experiments (nil restores adaptive routing).
    public func setOverride(_ route: ExecutionRoute?) { state.withLock { $0.override = route } }

    public func updateProfile(_ p: RouteProfile) { state.withLock { $0.profiles[p.route] = p } }

    public var profiles: [RouteProfile] { state.withLock { Array($0.profiles.values) } }

    public func stats(for route: ExecutionRoute, app: String?) -> RouteStats {
        state.withLock { $0.stats[Self.key(route, app)] ?? RouteStats() }
    }

    func estimatedStepCost(for route: ExecutionRoute, app: String?) -> Double {
        state.withLock { $0.sample(route, app: app)?.costEWMA ?? $0.profiles[route]?.costPerStepUSD ?? 0 }
    }

    static func key(_ r: ExecutionRoute, _ app: String?) -> String { "\(r.rawValue)|\(app ?? "*")" }

    public func record(route: ExecutionRoute, app: String?, success: Bool, latencyMs: Double, costUSD: Double?) {
        let a = config.ewmaAlpha
        state.withLock { st in
            for k in Set([Self.key(route, app), Self.key(route, nil)]) {
                var s = st.stats[k] ?? RouteStats()
                if success { s.successes += 1 } else { s.failures += 1 }
                s.latencyEWMA = s.latencyEWMA.map { (1 - a) * $0 + a * latencyMs } ?? latencyMs
                if let costUSD, costUSD.isFinite, costUSD >= 0 {
                    s.costEWMA = s.costEWMA.map { (1 - a) * $0 + a * costUSD } ?? costUSD
                }
                s.samples += 1
                st.stats[k] = s
            }
        }
    }

    public func decide(_ f: RoutingFeatures, clock: any MonotonicClock = SystemMonotonicClock()) -> RoutingDecision {
        let t0 = clock.nowNs()
        var decision = state.withLock { st -> RoutingDecision in
            var raw: [(ExecutionRoute, Bool, [String], Double, Double, Double)] = []  // route, feasible, reasons, p, L, C
            for route in ExecutionRoute.allCases {
                guard let prof = st.profiles[route] else { continue }
                var reasons: [String] = []
                var feasible = prof.available
                if !prof.available { reasons.append("unavailable (no provider/credentials)") }
                if f.risk == .blocked { feasible = false; reasons.append("blocked risk") }
                if prof.isRemote && f.localOnly { feasible = false; reasons.append("privacy: local-only mode") }

                let s = st.sample(route, app: f.appBundle)
                let alpha = prof.priorSuccesses + (s?.successes ?? 0)
                let beta = prof.priorFailures + (s?.failures ?? 0)
                var p = config.thompsonSampling ? st.rng.nextBeta(alpha: alpha, beta: beta) : alpha / (alpha + beta)

                switch route {
                case .deterministic:
                    if f.intentConfidence < config.minIntentConfidence {
                        feasible = false
                        reasons.append(String(format: "intent confidence %.2f < %.2f", f.intentConfidence, config.minIntentConfidence))
                    }
                    p *= max(f.intentConfidence, 0.01)
                case .semanticLocal, .semanticRemote:
                    if f.elementCount == 0 { feasible = false; reasons.append("no accessibility elements") }
                    else if f.semanticCoverage < config.minSemanticCoverage {
                        feasible = false
                        reasons.append(String(format: "semantic coverage %.2f < %.2f", f.semanticCoverage, config.minSemanticCoverage))
                    }
                    p *= min(1, 0.5 + f.semanticCoverage / 2)
                    if f.estimatedSteps > 3 { p *= 0.85; reasons.append("multi-step instruction lowers text-only success") }
                case .visualLocal, .visualRemote:
                    if f.semanticCoverage >= 0.8 && f.elementCount > 0 { p *= 0.97 }  // pixels add little when AX is rich
                    break
                }
                var latency = s?.latencyEWMA ?? prof.priorLatencyMs
                if !prof.isRemote { latency *= 1 + f.hardwareLoad }  // local inference slows under load
                let cost = s?.costEWMA ?? prof.costPerStepUSD
                if cost > f.remainingBudgetUSD { feasible = false; reasons.append("exceeds remaining budget") }
                let floor = config.reliabilityFloor[f.risk] ?? 0.5
                if p < floor && route != .deterministic {
                    feasible = false
                    reasons.append(String(format: "p=%.2f below floor %.2f for %@ risk", p, floor, f.risk.description))
                }
                raw.append((route, feasible, reasons, max(min(p, 0.999), 0.001), latency, cost))
            }

            func standalone(_ x: (ExecutionRoute, Bool, [String], Double, Double, Double)) -> (t: Double, c: Double) {
                let p = x.3
                return (x.4 + (1 - p) / p * (x.4 + config.recoveryPenaltyMs), x.5 / p)
            }
            var scores: [CandidateScore] = []
            for x in raw {
                let alts = raw.filter { $0.0 != x.0 && $0.1 }
                let best = alts.map(standalone).min { $0.t + config.msPerUSD * $0.c < $1.t + config.msPerUSD * $1.c }
                let altT = best?.t ?? config.recoveryPenaltyMs * 4
                let altC = best?.c ?? 0
                let et = x.4 + (1 - x.3) * (config.recoveryPenaltyMs + altT)
                let ec = x.5 + (1 - x.3) * altC
                scores.append(CandidateScore(route: x.0, feasible: x.1, reasons: x.2, pSuccess: x.3, latencyMs: x.4,
                                             expectedTimeMs: et, expectedCostUSD: ec, objective: et + config.msPerUSD * ec))
            }
            scores.sort { ($0.feasible ? 0 : 1, $0.objective) < ($1.feasible ? 0 : 1, $1.objective) }
            if let o = st.override {
                let available = scores.contains { $0.route == o && $0.feasible }
                return RoutingDecision(chosen: available ? o : nil, candidates: scores, features: f,
                                       explanation: "manual override → \(o.rawValue)" + (available ? "" : " unavailable"), manualOverride: true, decisionLatencyUs: 0)
            }
            let chosen = scores.first(where: \.feasible)
            let expl: String
            if let c = chosen {
                expl = String(format: "%@: p=%.2f E[T]=%.0fms E[C]=$%.4f J=%.0f", c.route.rawValue, c.pSuccess,
                              c.expectedTimeMs, c.expectedCostUSD, c.objective)
            } else {
                expl = "no feasible route: " + scores.map { "\($0.route.rawValue)(\($0.reasons.joined(separator: "; ")))" }.joined(separator: ", ")
            }
            return RoutingDecision(chosen: chosen?.route, candidates: scores, features: f, explanation: expl,
                                   manualOverride: false, decisionLatencyUs: 0)
        }
        decision.decisionLatencyUs = Double(clock.nowNs() &- t0) / 1000
        return decision
    }
}

/// Small, seedable PRNG (reproducible experiments).
public struct SplitMix64: RandomNumberGenerator, Sendable {
    private var s: UInt64
    public init(seed: UInt64) { s = seed }

    public mutating func next() -> UInt64 {
        s &+= 0x9E3779B97F4A7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    public mutating func nextUniform() -> Double { Double(next() >> 11) / Double(1 << 53) }

    mutating func nextNormal() -> Double {
        let u1 = max(nextUniform(), 1e-12), u2 = nextUniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }

    /// Marsaglia–Tsang gamma sampler.
    mutating func nextGamma(_ shape: Double) -> Double {
        if shape < 1 { return nextGamma(shape + 1) * pow(nextUniform(), 1 / shape) }
        let d = shape - 1.0 / 3.0, c = 1 / (9 * d).squareRoot()
        while true {
            var x: Double, v: Double
            repeat { x = nextNormal(); v = 1 + c * x } while v <= 0
            v = v * v * v
            let u = nextUniform()
            if u < 1 - 0.0331 * x * x * x * x || log(u) < 0.5 * x * x + d * (1 - v + log(v)) { return d * v }
        }
    }

    public mutating func nextBeta(alpha: Double, beta: Double) -> Double {
        let x = nextGamma(alpha), y = nextGamma(beta)
        return x / (x + y)
    }
}

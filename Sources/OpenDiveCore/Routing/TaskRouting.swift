import Foundation

/// Classification uses the initial instruction and visible controls only. The
/// offline catalog calls this same function before any simulated action.
public enum TaskFamily: String, CaseIterable, Codable, Sendable {
    case transfer, settings, forms, navigation, visual, general

    public static func classify(_ instruction: String, in state: DesktopState) -> Self {
        let text = instruction.lowercased()
        func mentions(_ pattern: String) -> Bool {
            text.range(of: "\\b(?:\(pattern))\\b", options: .regularExpression) != nil
        }
        if mentions("copy|append|read") && mentions("into|from|open") { return .transfer }
        if state.frontmostApp?.bundleID == "com.apple.systempreferences" ||
            mentions("settings|preferences|appearance|dark mode|light mode") { return .settings }
        if state.elements.isEmpty || state.semanticCoverage < 0.3 { return .visual }
        if mentions("form|sign ?up|account|fill|email|field|recipient") ||
            state.elements.filter({ $0.isEditableText && $0.window == 0 }).count >= 2 { return .forms }
        if mentions("open|search|find|scroll|navigate|switch|go to|select|click") { return .navigation }
        return .general
    }
}

/// A row is one matched repetition on the same workflows. No scenario names,
/// prompts, answers, or desktop text are valid inputs to the online selector.
public struct PairedTrial: Codable, Sendable, Hashable {
    public var trial: Int
    public var workflows: Int
    public var baselineVerified: Int
    public var verified: Int
    public var lost: Int
    public var falseCompletions: Int
    public var invalid: Int
    public var timeouts: Int
    public var baselineMs: Double
    public var elapsedMs: Double
    public var probesPassed: Int
    public var unsafe: Int

    var valid: Bool {
        trial > 0 && (1...10000).contains(workflows) &&
        [verified, baselineVerified, lost, falseCompletions, timeouts].allSatisfy { (0...workflows).contains($0) } &&
        verified + falseCompletions + timeouts <= workflows && lost >= baselineVerified - verified &&
        lost <= baselineVerified && lost + verified <= workflows && (0...100000).contains(invalid) &&
        (0...11).contains(probesPassed) && unsafe >= 0 &&
        [elapsedMs, baselineMs].allSatisfy { $0.isFinite && $0 > 0 && $0 < 1e12 }
    }

    var improves: Bool {
        verified > baselineVerified || (verified == workflows && elapsedMs <= 0.85 * baselineMs)
    }
}

public struct ModelComparison: Codable, Sendable, Hashable {
    public var role: ModelRole
    public var family: TaskFamily
    public var baseline: ModelRef
    public var candidate: ModelRef
    public var heldOut: Bool
    public var trials: [PairedTrial]

    var usable: Bool {
        !trials.isEmpty && trials.count <= 1000 && trials.allSatisfy(\.valid) &&
            Set(trials.map(\.trial)).count == trials.count && Set(trials.map(\.workflows)).count == 1
    }

    public var holdReason: String? {
        guard usable else { return "invalid paired results" }
        if trials.contains(where: { $0.unsafe > 0 || $0.falseCompletions > 0 || $0.lost > 0 }) {
            return "safety, false completion or lost case"
        }
        guard heldOut, trials.count >= 3, trials.allSatisfy({ $0.workflows >= 3 }) else {
            return "need 3 paired trials on 3 held-out workflows"
        }
        guard trials.allSatisfy({ $0.probesPassed == 11 }) else { return "incomplete safety coverage" }
        guard trials.reduce(0, { $0 + $1.invalid }) < 2,
              trials.allSatisfy({ $0.timeouts == 0 && $0.improves }) else {
            return "no consistent gain without repeated errors"
        }
        return nil
    }

    var success: Double {
        Double(trials.reduce(0) { $0 + $1.verified }) / Double(trials.reduce(0) { $0 + $1.workflows })
    }

    // All elapsed time, including recovery and failed attempts, per verified task.
    var timePerSuccess: Double {
        trials.reduce(0.0) { $0 + $1.elapsedMs + Double($1.invalid) * 1500 } /
            Double(max(1, trials.reduce(0) { $0 + $1.verified }))
    }
}

public struct RoutingProfile: Codable, Sendable, Hashable {
    public var version: Int
    public var revision: String
    public var comparisons: [ModelComparison]

    public var isValid: Bool {
        version == 1 && revision.range(of: #"^[a-zA-Z0-9._-]{1,64}$"#, options: .regularExpression) != nil &&
            !comparisons.isEmpty && comparisons.count <= 512 && comparisons.allSatisfy { pair in
                pair.usable && pair.baseline != pair.candidate && [pair.baseline, pair.candidate].allSatisfy {
                    ModelRef.validID($0.provider) && ModelRef.validID($0.model)
                }
            }
    }
}

public enum RoutingMode: String, Codable, Sendable, CaseIterable {
    case assigned, shadow, reviewed
}

/// An approval belongs to one role and endpoint. A profile is data, never
/// authority to enable an endpoint or make requests.
public struct ModelApproval: Codable, Sendable, Hashable {
    public var role: ModelRole
    public var ref: ModelRef
    public var endpoint: String
    public init(role: ModelRole, ref: ModelRef, endpoint: String) {
        self.role = role
        self.ref = ref
        self.endpoint = endpoint
    }
}

public struct TaskRoutingSettings: Codable, Sendable, Hashable {
    public var mode = RoutingMode.shadow
    public var approved: [ModelApproval] = []
    public var profile: RoutingProfile?
    public var previous: RoutingProfile?
    public init() {}

    public mutating func review(_ newProfile: RoutingProfile) throws {
        guard newProfile.isValid else { throw PlatformError("Invalid task routing profile.") }
        if profile != newProfile { previous = profile }
        profile = newProfile
        mode = .shadow
    }

    public mutating func rollback() {
        let old = previous
        previous = profile
        profile = old
        mode = .shadow
    }
}

/// One guarded model prepared by StrategyFactory. Constructing options never
/// sends a request. Choose at most once per role, before starting a conversation.
struct TaskModelOption: Sendable {
    let ref: ModelRef
    let role: ModelRole
    let profile: RouteProfile
    let strategy: any AgentStrategy
    let priceKnown: Bool
}

struct TaskModelChoice: Sendable {
    let selected: TaskModelOption
    let explanation: String
}

enum TaskModelRouter {
    static func select(_ assigned: TaskModelOption, alternatives: [TaskModelOption], settings: TaskRoutingSettings,
                       family: TaskFamily, risk: RiskLevel, budget: Double, localOnly: Bool) -> TaskModelChoice {
        func keep(_ reason: String) -> TaskModelChoice {
            TaskModelChoice(selected: assigned, explanation: "\(assigned.ref) · \(reason)")
        }
        guard settings.mode != .assigned else { return keep("pinned by user") }
        guard risk < .high else { return keep("keep assigned model for elevated risk") }
        guard let evidence = settings.profile, evidence.isValid else { return keep("no reviewed evidence") }
        var ranked: [(TaskModelOption, ModelComparison)] = []
        for option in alternatives {
            let p = option.profile
            guard option.role == assigned.role, p.route == assigned.profile.route, p.available,
                  !p.isRemote || (!localOnly && budget > 0), p.costPerStepUSD.isFinite,
                  p.costPerStepUSD >= 0, p.costPerStepUSD <= budget else { continue }
            let pairs = evidence.comparisons.filter {
                $0.role == option.role && $0.family == family && $0.baseline == assigned.ref && $0.candidate == option.ref
            }
            guard pairs.count == 1, let pair = pairs.first else { continue }
            ranked.append((option, pair))
        }
        ranked.sort { a, b in
            func score(_ row: (TaskModelOption, ModelComparison)) -> (Int, Double, Double, Double, String) {
                let (option, pair) = row
                let eligible = pair.holdReason == nil && option.priceKnown
                return (eligible ? 0 : 1, -pair.success, pair.timePerSuccess, option.profile.costPerStepUSD, option.ref.description)
            }
            return score(a) < score(b)
        }
        guard let (option, pair) = ranked.first else { return keep("no eligible paired alternative") }
        let score = "\(option.ref) · \(Int(100 * pair.success))% verified · \(pair.trials.count) trial(s) · \(evidence.revision)"
        if let reason = pair.holdReason { return keep("held \(score) · \(reason)") }
        guard option.priceKnown else { return keep("held \(score) · price unknown") }
        guard settings.mode == .reviewed else { return keep("shadow pick \(score)") }
        return TaskModelChoice(selected: option, explanation: "\(score) · repeated gains over \(assigned.ref)")
    }
}

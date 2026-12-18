import Foundation

/// Visit each named window for preflight, execution, and a final readback.
/// Switching focus is itself a proposed action, never a side channel. A
/// changed field is never rebound, and a failed audit never replays input.
struct AppSequence: Sendable {
    private enum Pass { case inspect, edit, audit }
    private struct Switch: Sendable {
        let app: AppIdentity
        let window: WindowSnapshot
        let prior: Int?
        let destination: String
    }

    private let plan: AppPlan
    private var bound: [VerifiedEdits] = []
    private var visited = Set<Int32>()
    private var pass: Pass = .inspect
    private var index = 0
    private var switching: Switch?
    private var arrived = false
    private var attempted = false
    private var finished = false

    init(_ plan: AppPlan) { self.plan = plan }

    private static func visible(_ state: DesktopState) -> Bool {
        guard let app = state.frontmostApp, let bundle = app.bundleID, !bundle.isEmpty,
              !RiskClassifier.shellApps.contains(bundle), !RiskClassifier.sensitiveApps.contains(bundle),
              let window = state.focusedWindow, window.appPID == app.pid, window.isFocused,
              state.accessibilityComplete, state.windows.first == window,
              !state.windows.contains(where: \.isModal) else { return false }
        return true
    }

    private mutating func activate(from state: DesktopState, prior: Int?) -> StrategyStep {
        guard let app = state.frontmostApp, let window = state.focusedWindow else { return .fail(reason: "Lost app focus.") }
        let target = plan.stages[index].app
        switching = Switch(app: app, window: window, prior: prior, destination: target)
        let kind: String = switch pass { case .inspect: "Inspect"; case .edit: "Edit"; case .audit: "Verify" }
        return .act([ProposedAction(kind: .activateApp(target), source: .deterministic(rule: "app-sequence"))],
                    note: "\(kind) \(target) · \(index + 1) of \(plan.stages.count)")
    }

    mutating func next(_ state: DesktopState, outcomes: [ActionOutcome]) -> StrategyStep {
        let failure = StrategyStep.fail(reason: "An app, control, or saved value changed. Stopped without replaying earlier edits.")
        guard Self.visible(state), outcomes.allSatisfy(\.succeeded), switching == nil, let app = state.frontmostApp else {
            return failure
        }
        let stage = plan.stages[index]
        if app.name.caseInsensitiveCompare(stage.app) != .orderedSame {
            guard !attempted, !arrived else { return failure }
            attempted = true
            return activate(from: state, prior: nil)
        }
        attempted = true
        arrived = false
        switch pass {
        case .inspect:
            guard visited.insert(app.pid).inserted else { return failure }
            let checked: VerifiedEdits
            if let entry = stage.entry {
                guard app.bundleID == "test.opendive.workspace." + stage.app.lowercased(),
                      let receipt = VerifiedEdits(entries: [entry], initial: state) else { return failure }
                checked = receipt
            } else {
                checked = VerifiedEdits(checked: stage.edits, initial: state)
            }
            guard checked.intactStage(state) else {
                return .fail(reason: "Could not bind every requested control in \(stage.app). No edits made.")
            }
            bound.append(checked)
        case .edit:
            let step = bound[index].next(state, outcomes: outcomes)
            guard case .done = step else { return step }
        case .audit:
            guard bound[index].verified(state) else { return failure }
            if index == plan.stages.count - 1 {
                finished = true
                return .done(summary: "Rechecked all \(plan.stages.count) requested apps in order.")
            }
        }
        let from = index
        index += 1
        if index == plan.stages.count {
            index = 0
            pass = pass == .inspect ? .edit : .audit
        }
        return activate(from: state, prior: from)
    }

    func permits(_ p: ActionProposal, in state: DesktopState) -> Bool {
        guard !finished, Self.visible(state) else { return false }
        if let switching {
            guard p.kind == .activateApp(switching.destination), p.target == .none,
                  state.frontmostApp == switching.app, state.focusedWindow == switching.window else { return false }
            if let prior = switching.prior { return bound[prior].intactStage(state) }
            return true
        }
        return pass == .edit && !arrived && bound[index].permits(p, in: state)
    }

    mutating func executed(_ p: ActionProposal, in state: DesktopState) {
        if switching != nil {
            switching = nil
            arrived = true
        } else if pass == .edit { bound[index].executed(p, in: state) }
    }

    func verified(_ state: DesktopState) -> Bool {
        finished && pass == .audit && bound[index].verified(state)
    }
}

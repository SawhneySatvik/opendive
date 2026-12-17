import Foundation

/// Evidence for fully named, single-window requests. Independent of the
/// strategy, model claims, proposal postconditions and simulator goal checks.
/// No proposed actions, inferred control names or persisted field contents.
struct TaskReadback: Sendable {
    private struct Goal: Sendable {
        enum Expected: Sendable {
            case value(String)
            case selected(Bool)
            case parent(UIElementSnapshot)
        }
        let control: UIElementSnapshot
        let expected: Expected
    }
    private let app: AppIdentity
    private let window: WindowSnapshot
    private let goals: [Goal]
    private let button: UIElementSnapshot?
    private var committed = false

    static func requiresEffect(_ request: String) -> Bool {
        IntentParser.match(request, #"^\s*(?:(?:can|could|would) you )?(?:please )?(?:make|set|toggle|enable|disable|change|turn|swap|drag|move|press|click|tap|fill|update|copy|type|put|submit|send|save|apply|add|create|remove|replace|delete|export|increase|decrease|double|assign|reorder|switch|adjust|activate|mute|unmute)\b"#) != nil
    }

    private static func unique(_ label: String, _ state: DesktopState) -> UIElementSnapshot? {
        let matches = state.elements.filter {
            $0.pid == state.frontmostApp?.pid && $0.window == 0 &&
            $0.displayName.caseInsensitiveCompare(label) == .orderedSame
        }
        guard matches.count == 1, let control = matches.first, !control.isSecure,
              control.title != nil || control.label != nil, control.frame?.isEmpty == false else { return nil }
        return control
    }

    private static func selected(_ element: UIElementSnapshot) -> Bool? {
        if element.value == "1" || (element.value == nil && element.isSelected) { return true }
        if element.value == "0" && !element.isSelected { return false }
        return nil
    }

    init?(_ instruction: String, initial s: DesktopState) {
        guard s.accessibilityComplete, let app = s.frontmostApp, let window = s.focusedWindow,
              s.windows.first == window, window.isFocused, window.appPID == app.pid,
              !s.windows.contains(where: \.isModal) else { return nil }
        let spec = IntentParser.parse(instruction)
        guard spec.confidence == 1, (1...6).contains(spec.steps.count) else { return nil }
        var goals: [Goal] = []
        var commit: UIElementSnapshot?
        for (i, step) in spec.steps.enumerated() {
            switch step {
            case .setField(let name, let value):
                guard let field = Self.unique(name, s), field.isEnabled, field.value != nil,
                      field.isEditableText || field.role == "AXPopUpButton" else { return nil }
                goals.append(Goal(control: field, expected: .value(value)))
            case .toggle(let name, let desired):
                guard let flag = Self.unique(name, s), flag.isEnabled,
                      ["AXCheckBox", "AXSwitch"].contains(flag.role), let old = Self.selected(flag) else { return nil }
                goals.append(Goal(control: flag, expected: .selected(desired ?? !old)))
            case .drag(let source, let destination):
                guard let row = Self.unique(source, s), row.role == "AXRow",
                      let group = Self.unique(destination, s), group.role == "AXGroup" else { return nil }
                goals.append(Goal(control: row, expected: .parent(group)))
            case .activate(let name, .left, 1) where i == spec.steps.count - 1:
                guard let control = Self.unique(name, s), control.role == "AXButton" else { return nil }
                commit = control
            default: return nil
            }
        }
        guard Set(goals.map { $0.control.id }).count == goals.count else { return nil }
        self.goals = goals
        button = commit
        self.app = app
        self.window = window
    }

    private func intact(_ state: DesktopState) -> Bool {
        state.accessibilityComplete && state.frontmostApp == app && state.focusedWindow == window &&
        state.windows.first == window && !state.windows.contains(where: \.isModal)
    }

    private func same(_ prior: UIElementSnapshot, in state: DesktopState) -> UIElementSnapshot? {
        guard let e = Self.unique(prior.displayName, state), e.id == prior.id, e.role == prior.role else { return nil }
        return e
    }

    private func valuesMatch(_ state: DesktopState) -> Bool {
        guard intact(state) else { return false }
        return goals.allSatisfy { goal in
            guard let e = same(goal.control, in: state) else { return false }
            switch goal.expected {
            case .value(let expected):
                guard let current = e.value else { return false }
                if e.role == "AXPopUpButton" { return expected.caseInsensitiveCompare(current) == .orderedSame }
                return current.utf8.elementsEqual(expected.utf8)
            case .selected(let expected): return Self.selected(e) == expected
            case .parent(let group): return same(group, in: state) != nil && e.parent == group.id
            }
        }
    }

    private func target(_ p: ActionProposal, _ s: DesktopState) -> UIElementSnapshot? {
        switch p.target {
        case .element(let ref): return s.element(ref.id)
        case .point(let point): return s.hitTest(point)
        case .none: return nil
        }
    }

    /// A final button may dismiss the form. Check values on a fresh observation
    /// at the commit boundary, even inside a batch. Never replay a commit.
    func permits(_ p: ActionProposal, in state: DesktopState) -> Bool {
        guard !p.kind.isReadOnly else { return true }
        guard !committed else { return false }
        guard let button, p.kind == .press || p.kind.isPointerActivation,
              let hit = target(p, state), hit.role == "AXButton" else { return true }
        guard hit.id == button.id, same(button, in: state) != nil, hit.isEnabled,
              p.kind == .press || p.kind == .click(button: .left, count: 1, modifiers: []) else { return false }
        return valuesMatch(state)
    }

    mutating func executed(_ p: ActionProposal, in state: DesktopState) {
        if let button, p.kind == .press || p.kind == .click(button: .left, count: 1, modifiers: []),
           target(p, state)?.id == button.id, permits(p, in: state) { committed = true }
    }

    func verified(_ state: DesktopState) -> Bool {
        if button != nil {
            guard committed else { return false }
            // A press is evidence of interaction, never a receipt for an external operation.
            if goals.isEmpty { return true }
        }
        return valuesMatch(state)
    }

    var detail: String {
        button == nil ? "Read back all named controls in the original window." :
            "Check the requested button was executed once with the requested values."
    }
}

/// For a model-led change without a complete named goal, demand at least
/// evidence of observable effects. Focus, waits, navigation and frame counters
/// alone cannot establish a write. This cannot certify the user's entire intent.
struct ObservedEffects: Sendable {
    private enum Expectation: Sendable {
        case value(String)
        case toggle(Bool)
        case insertion(String)
    }
    private struct Write: Sendable {
        var original: UIElementSnapshot
        var expected: Expectation
    }
    private var writes: [ElementID: Write] = [:]
    private var window: WindowSnapshot?
    private var uncertain = false
    private var requestedKey: ActionKind?
    private var keyCount = 0

    init(_ instruction: String) {
        let parsed = IntentParser.parse(instruction)
        if parsed.confidence == 1, parsed.steps.count == 1,
           case .key(let key, let count) = parsed.steps[0] {
            requestedKey = .keyPress(key, repeatCount: count)
        }
    }

    mutating func record(_ action: ActionProposal, before state: DesktopState) {
        if let requestedKey, !action.kind.isReadOnly {
            if action.kind == requestedKey { keyCount += 1 } else { uncertain = true }
            return
        }
        let target: UIElementSnapshot? = switch action.target {
        case .element(let ref): state.element(ref.id)
        case .point(let p): state.hitTest(p)
        case .none: state.focusedElement
        }
        let expected: Expectation
        switch action.kind {
        case .setValue(let value): expected = .value(value)
        case .typeText(let text): expected = .insertion(text)
        case .press, .click:
            guard let target, ["AXSwitch", "AXCheckBox"].contains(target.role) else { return }
            expected = .toggle(!(target.value == "1" || target.isSelected))
        default: return
        }
        guard let target, !target.isSecure, target.window == 0, target.pid == state.frontmostApp?.pid,
              state.accessibilityComplete, let focus = state.focusedWindow, focus == state.windows.first, !focus.isModal,
              window == nil || focus == window else { uncertain = true; return }
        window = focus
        writes[target.id] = Write(original: writes[target.id]?.original ?? target, expected: expected)
    }

    func confirmed(in s: DesktopState) -> Bool {
        if requestedKey != nil { return !uncertain && keyCount == 1 }
        guard !uncertain, !writes.isEmpty, let window, s.focusedWindow == window, s.windows.first == window,
              s.frontmostApp?.pid == window.appPID, s.accessibilityComplete, !s.windows.contains(where: \.isModal) else { return false }
        return writes.allSatisfy { id, write in
            let prior = write.original
            guard let now = s.element(id), now.pid == prior.pid, now.window == 0, now.role == prior.role,
                  !now.isSecure, now.displayName == prior.displayName,
                  now.value != prior.value || now.isSelected != prior.isSelected else { return false }
            switch write.expected {
            case .value(let value): return now.value?.utf8.elementsEqual(value.utf8) == true
            case .toggle(let on):
                return on ? now.value == "1" || (now.value == nil && now.isSelected) : now.value == "0" && !now.isSelected
            case .insertion(let text):
                guard !text.isEmpty, let old = prior.value, let value = now.value else { return false }
                return value.components(separatedBy: text).count > old.components(separatedBy: text).count
            }
        }
    }
}

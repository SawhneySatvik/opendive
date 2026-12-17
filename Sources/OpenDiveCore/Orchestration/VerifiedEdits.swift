import Foundation

/// A bounded set of requested values. All routes use the same original controls,
/// per-action checks and final readback. Only local routes consume the suggested step.
struct VerifiedEdits: Sendable {
    private struct Change: Sendable {
        let role, label, value: String
        var protected = false
        var numberSource = false

        func control(in s: DesktopState) -> UIElementSnapshot? {
            let matches = s.elements.filter {
                $0.window == 0 && $0.pid == s.frontmostApp?.pid && $0.role == role &&
                (numberSource ? Self.number($0, named: label) != nil : $0.displayName.caseInsensitiveCompare(label) == .orderedSame)
            }
            guard matches.count == 1, let e = matches.first, e.isEnabled, !e.isSecure,
                  e.frame?.isEmpty == false else { return nil }
            return e
        }

        static func number(_ e: UIElementSnapshot, named name: String) -> String? {
            guard e.role == "AXStaticText", e.displayName.utf8.count <= 120 else { return nil }
            if e.displayName.caseInsensitiveCompare(name) == .orderedSame,
               let v = e.value, IntentParser.match(v, #"^-?[0-9]{1,9}$"#) != nil { return v }
            guard let m = IntentParser.match(e.displayName, #"^(.+?)\s*[:·=]\s*(-?[0-9]{1,9})$"#),
                  m[1].caseInsensitiveCompare(name) == .orderedSame,
                  e.value == nil || e.value == e.displayName || e.value == m[2] else { return nil }
            return m[2]
        }

        func read(_ e: UIElementSnapshot) -> String? {
            if numberSource { return Self.number(e, named: label) }
            switch role {
            case "AXButton": return "press"
            case "AXCheckBox", "AXSwitch", "AXRadioButton":
                if e.value == "1" || (e.value == nil && e.isSelected) { return "1" }
                return e.value == "0" && !e.isSelected ? "0" : nil
            default: return e.value
            }
        }

        var kind: ActionKind { role == "AXTextField" || role == "AXTextArea" || role == "AXPopUpButton" ? .setValue(value) : .press }
    }

    private static let settingsID = "com.apple.systempreferences"
    let natural: Bool
    private var suffix: String?
    private let settings: Bool
    private let changes: [Change]
    private var app: AppIdentity?
    private var window: WindowSnapshot?
    private var original: [UIElementSnapshot] = []
    private var written: Set<ElementID> = []
    private var opened = false
    private var navigated = false
    private var deferred = false
    private var invalid = false

    init?(_ text: String, initial: DesktopState) {
        if let plan = Self.parse(text) {
            settings = plan.settings
            changes = plan.changes
            natural = false
        } else if let plan = NaturalEditPlan(text) {
            settings = false
            natural = true
            if case .append(_, let text) = plan.edits.first { suffix = text }
            changes = Self.resolve(plan, in: initial) ?? []
            invalid = changes.isEmpty
        } else { return nil }
        app = initial.frontmostApp
        window = initial.focusedWindow
        bind(initial)
    }

    /// Resolve every operand and every exception before any input. Never treat
    /// UI data as a new instruction. Only a literal suffix or integer arithmetic
    /// can derive a write from an existing value.
    private static func resolve(_ plan: NaturalEditPlan, in state: DesktopState) -> [Change]? {
        var result: [Change] = []
        func target(_ name: String) -> UIElementSnapshot? {
            let matches = state.elements.filter {
                $0.pid == state.frontmostApp?.pid && $0.window == 0 &&
                $0.displayName.caseInsensitiveCompare(name) == .orderedSame
            }
            guard matches.count == 1, let e = matches.first, !e.isSecure, e.isEnabled,
                  e.frame?.isEmpty == false, e.title != nil || e.label != nil else { return nil }
            return e
        }
        func number(_ label: String) -> Change? {
            let change = Change(role: "AXStaticText", label: label, value: "", protected: true, numberSource: true)
            guard let e = change.control(in: state), let value = change.read(e) else { return nil }
            return Change(role: change.role, label: label, value: value, protected: true, numberSource: true)
        }
        func field(_ label: String, _ value: String) -> Change? {
            guard let e = target(label), ["AXTextField", "AXTextArea"].contains(e.role),
                  e.actions.contains("AXSetValue"), let old = e.value, !SecretHeuristics.containsSecret(old) else { return nil }
            return Change(role: e.role, label: label, value: value)
        }
        for item in plan.edits {
            switch item {
            case .flag(let label, let on):
                guard let e = target(label), ["AXCheckBox", "AXSwitch"].contains(e.role),
                      e.actions.contains("AXPress") else { return nil }
                result.append(Change(role: e.role, label: label, value: on ? "1" : "0"))
            case .keep(let label, let expected):
                guard let e = target(label), ["AXCheckBox", "AXSwitch", "AXTextField", "AXTextArea", "AXPopUpButton"].contains(e.role),
                      let value = Change(role: e.role, label: label, value: "").read(e) else { return nil }
                if let expected {
                    guard ["AXCheckBox", "AXSwitch"].contains(e.role), value == (expected ? "1" : "0") else { return nil }
                }
                result.append(Change(role: e.role, label: label, value: value, protected: true))
            case .append(let label, let suffix):
                guard let old = target(label)?.value, old.utf8.count <= 512,
                      !suffix.trimmingCharacters(in: .whitespaces).isEmpty, let change = field(label, old + suffix) else { return nil }
                if label.lowercased() == "path", plan.edits.count > 1, case .press = plan.edits.last {
                    guard IntentParser.match(old, #"^(/[a-z0-9_-]+)+$"#) != nil else { return nil }
                }
                result.append(change)
            case .field(let label, let value):
                guard let change = field(label, value) else { return nil }
                result.append(change)
            case .choice(let label, let value):
                guard let e = target(label), e.role == "AXPopUpButton", e.actions.contains("AXSetValue") else { return nil }
                result.append(Change(role: e.role, label: label, value: value))
            case .difference(let left, let right, let label):
                guard let a = number(left), let b = number(right), let x = Int(a.value), let y = Int(b.value),
                      let change = field(label, String(x - y)) else { return nil }
                result += [a, b, change]
            case .press(let label):
                guard let e = target(label), e.role == "AXButton", e.actions.contains("AXPress") else { return nil }
                result.append(Change(role: e.role, label: label, value: "press"))
            }
        }
        return result
    }

    private static func parse(_ text: String) -> (settings: Bool, changes: [Change])? {
        guard text.utf8.count <= 1024 else { return nil }
        let instruction = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let edits = Self.appearance(instruction) {
            return (true, edits)
        } else {
            // The user must specify both the interruption and its exact disposition.
            let pattern = #"^(?:please )?set (?:the )?([a-z][a-z ]{0,30}?) to "([^"\r\n]+)", (?:then )?defer (?:any |the )?software update with Later, (?:then )?set (?:the )?([a-z][a-z ]{0,30}?) to "([^"\r\n]+)"\.?$"#
            guard let m = IntentParser.match(instruction, pattern), m[1].lowercased() != m[3].lowercased() else { return nil }
            return (false, [Change(role: "AXTextField", label: m[1], value: m[2]),
                            Change(role: "AXTextField", label: m[3], value: m[4])])
        }
    }

    static func preview(_ text: String) -> [String]? {
        guard let plan = parse(text) else { return NaturalEditPlan(text)?.preview }
        var steps = plan.changes.map { edit in
            switch edit.role {
            case "AXRadioButton": return "Use \(edit.label) appearance"
            case "AXCheckBox": return "Turn \(edit.value == "1" ? "on" : "off") wallpaper tinting"
            default: return "Set \(edit.label) to “\(edit.value)”"
            }
        }
        if plan.settings { steps.insert("Open System Settings → Appearance if needed", at: 0) }
        else { steps.insert("If a Software Update dialog interrupts, choose Later once", at: 1) }
        steps.append("Verify all requested values")
        return steps
    }

    private static func appearance(_ text: String) -> [Change]? {
        guard let m = IntentParser.match(text, #"^(?:please )?in system settings,? (.+?)\.?$"#) else { return nil }
        let clauses = m[1].replacingOccurrences(of: #"\s*,?\s+and\s+"#, with: ",", options: [.regularExpression, .caseInsensitive])
            .components(separatedBy: ",")
        guard (2...3).contains(clauses.count) else { return nil }
        var edits: [Change] = []
        for part in clauses {
            let clause = part.trimmingCharacters(in: .whitespaces).lowercased()
                .replacingOccurrences(of: #"^(?:and |then )?(?:use |set )?"#, with: "", options: .regularExpression)
            if let match = IntentParser.match(clause, #"^(light|dark|auto) appearance$"#) {
                edits.append(Change(role: "AXRadioButton", label: match[1].capitalized, value: "1"))
            } else if let match = IntentParser.match(clause, #"^(multicolor|blue|purple|pink|red|orange|yellow|green|graphite) accent(?: color)?$"#) {
                edits.append(Change(role: "AXPopUpButton", label: "Accent color", value: match[1].capitalized))
            } else if let match = IntentParser.match(clause, #"^(enable|disable|turn on|turn off) wallpaper tinting(?: in windows)?$"#) {
                edits.append(Change(role: "AXCheckBox", label: "Allow wallpaper tinting in windows",
                                    value: ["enable", "turn on"].contains(match[1]) ? "1" : "0"))
            } else { return nil }
        }
        return Set(edits.map(\.role)).count == edits.count ? edits : nil
    }

    var explanation: String {
        if natural { return "verify exact targets, values and preserved controls" }
        return settings ? "verify each requested Appearance setting" : "verify both fields and defer only the specified software update"
    }

    private var mustOpen: Bool { settings && app?.bundleID != Self.settingsID }
    private var mustNavigate: Bool { settings && !mustOpen && window?.title != "Appearance" }

    /// Bind only at the initial observation or immediately after our own navigation.
    /// Never rebind a field when the user, a modal or a model changes focus.
    private mutating func bind(_ s: DesktopState) {
        guard let current = s.frontmostApp, !s.windows.contains(where: \.isModal) else { invalid = true; return }
        if mustOpen && !opened {
            if current.name.caseInsensitiveCompare("System Settings") == .orderedSame { invalid = true }
            return
        }
        guard s.accessibilityComplete, let focus = s.focusedWindow, focus.isFocused, s.windows.first == focus,
              focus.appPID == current.pid, !settings || current.bundleID == Self.settingsID,
              !navigated || (app == current && focus.title == "Appearance") else { invalid = true; return }
        app = current
        window = focus
        if mustNavigate { return }
        original = changes.compactMap { $0.control(in: s) }
        invalid = invalid || original.count != changes.count || Set(original.map(\.id)).count != changes.count ||
            changes.contains { $0.value.utf8.count > 512 || (!$0.protected && $0.value.trimmingCharacters(in: .whitespaces).isEmpty) ||
                $0.value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil ||
                SecretHeuristics.containsSecret($0.value) }
    }

    private func intact(_ s: DesktopState) -> Bool {
        !invalid && s.frontmostApp == app && s.focusedWindow == window && !s.windows.contains(where: \.isModal) &&
            (mustOpen || (s.accessibilityComplete && s.windows.first == window))
    }

    /// Preflight every target before the first edit. Once written, a value must
    /// stay correct. An unrelated change to a pending field stops the sequence.
    private func pending(_ s: DesktopState) -> [(Change, UIElementSnapshot)]? {
        guard intact(s), original.count == changes.count else { return nil }
        var remaining: [(Change, UIElementSnapshot)] = []
        for (edit, prior) in zip(changes, original) {
            guard let e = edit.control(in: s), e.id == prior.id, let actual = edit.read(e) else { return nil }
            if natural {
                let matches = s.elements.filter {
                    $0.pid == app?.pid && $0.window == 0 && $0.displayName.caseInsensitiveCompare(edit.label) == .orderedSame
                }
                guard edit.numberSource || matches.count == 1 else { return nil }
                if !edit.protected && !e.actions.contains(edit.kind == .press ? "AXPress" : "AXSetValue") { return nil }
            }
            let matches = natural && edit.role == "AXPopUpButton" && !edit.protected
                ? actual.caseInsensitiveCompare(edit.value) == .orderedSame
                : actual.utf8.elementsEqual(edit.value.utf8)
            if edit.protected {
                guard matches else { return nil }
                continue
            }
            if edit.role == "AXButton" {
                if !written.contains(e.id) { remaining.append((edit, e)) }
                continue
            }
            if written.contains(e.id) {
                guard matches else { return nil }
            } else {
                guard let old = edit.read(prior), actual.utf8.elementsEqual(old.utf8) else { return nil }
                if !matches { remaining.append((edit, e)) }
            }
        }
        return remaining
    }

    private func later(_ s: DesktopState) -> UIElementSnapshot? {
        guard !natural, !settings, !invalid, !deferred, original.count == 2, written == [original[0].id],
              s.accessibilityComplete, s.frontmostApp == app, s.windows.count == 2,
              let modal = s.focusedWindow, modal == s.windows.first, modal.isFocused, modal.isModal,
              modal.title == "Software Update", modal.appPID == app?.pid, var underlying = window else { return nil }
        underlying.isFocused = false
        guard s.windows[1] == underlying else { return nil }
        return Change(role: "AXButton", label: "Later", value: "").control(in: s)
    }

    private func proposal(_ s: DesktopState) -> ProposedAction? {
        let source = ProposalSource.deterministic(rule: "verified-edits")
        if let button = later(s) {
            return ProposedAction(kind: .press, target: .element(ElementRef(button)), source: source)
        }
        guard intact(s) else { return nil }
        if mustOpen && !opened {
            return ProposedAction(kind: .activateApp("System Settings"), source: source)
        }
        if mustNavigate && !navigated, let row = Change(role: "AXRow", label: "Appearance", value: "").control(in: s) {
            return ProposedAction(kind: .press, target: .element(ElementRef(row)), source: source)
        }
        guard let (edit, e) = pending(s)?.first else { return nil }
        return ProposedAction(kind: edit.kind, target: .element(ElementRef(e)), source: source)
    }

    mutating func next(_ s: DesktopState, outcomes: [ActionOutcome]) -> StrategyStep {
        if (mustOpen && opened) || (mustNavigate && navigated) { bind(s) }
        let interrupted = later(s) != nil
        guard outcomes.allSatisfy({ outcome in
            if outcome.succeeded { return true }
            switch outcome.status {
            case .stale, .skipped: return interrupted
            default: return false
            }
        }) else { return .fail(reason: "A requested edit failed or changed. Check the current values.") }
        if verified(s) {
            let summary = changes.last?.role == "AXButton"
                ? "Pressed the requested button once and rechecked the original controls."
                : "Verified all requested values in the same window."
            return .done(summary: summary)
        }
        guard let action = proposal(s) else {
            return .fail(reason: "Could not verify the original window, requested controls or their values. Review the changes.")
        }
        return .act([action], note: interrupted ? "Defer this software update once and recheck the original fields." : explanation)
    }

    func verified(_ s: DesktopState) -> Bool { pending(s)?.isEmpty == true }

    /// A semantic model may express "append" as focus + type. Never assume
    /// the caret is at the end. Normalize only that exact pair into a single
    /// replacement of the unchanged field, before proposal stamping and policy.
    func normalizeAppend(_ actions: [ProposedAction], in state: DesktopState) -> [ProposedAction] {
        guard let suffix, actions.count == 2, actions.allSatisfy({ $0.callID == nil }),
              actions[0].kind == .focus, actions[1].target == .none,
              case .typeText(let text) = actions[1].kind, text.utf8.elementsEqual(suffix.utf8),
              let expected = proposal(state), case .setValue = expected.kind,
              actions[0].target == expected.target, actions[0].source == actions[1].source else { return actions }
        var normalized = actions[1]
        normalized.kind = expected.kind
        normalized.target = expected.target
        return [normalized]
    }

    func permits(_ p: ActionProposal, in s: DesktopState) -> Bool {
        if p.kind.isReadOnly { return true }
        guard let expected = proposal(s) else { return false }
        if case .activateApp = expected.kind { return p.kind == expected.kind && p.target == .none }
        guard case .element(let ref) = expected.target else { return false }
        let id: ElementID?
        switch p.target {
        case .element(let ref): id = ref.id
        case .point(let point): id = s.hitTest(point)?.id
        case .none: id = nil
        }
        guard id == ref.id else { return false }
        if case .setValue(let value) = expected.kind, case .setValue(let proposed) = p.kind {
            if natural, s.element(ref.id)?.role == "AXPopUpButton" {
                return proposed.caseInsensitiveCompare(value) == .orderedSame
            }
            return proposed.utf8.elementsEqual(value.utf8)
        }
        return p.kind == expected.kind || (expected.kind == .press &&
            p.kind == .click(button: .left, count: 1, modifiers: []))
    }

    mutating func executed(_ p: ActionProposal, in s: DesktopState) {
        guard !p.kind.isReadOnly else { return }
        if mustOpen { opened = true }
        else if mustNavigate { navigated = true }
        else if later(s) != nil { deferred = true }
        else if let (_, e) = pending(s)?.first { written.insert(e.id) }
    }
}

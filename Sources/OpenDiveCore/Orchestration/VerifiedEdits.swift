import Foundation

/// A bounded set of requested values. All routes use the same original controls,
/// per-action checks and final readback. Only local routes consume the suggested step.
struct VerifiedEdits: Sendable {
    private struct Change: Sendable {
        let role, label: String
        var value: String
        var protected = false
        var numberSource = false
        var inspectCodec = false
        var destination: UIElementSnapshot?
        var binding: ControlBinding?
        var quantity: MeasuredAmount?

        func control(in s: DesktopState) -> UIElementSnapshot? {
            let matches = s.elements.filter {
                $0.window == 0 && $0.pid == s.frontmostApp?.pid && $0.role == role &&
                (role == "AXStaticText" ? VisibleOperands.read($0)?.label.caseInsensitiveCompare(label) == .orderedSame
                    : $0.displayName.caseInsensitiveCompare(label) == .orderedSame)
            }
            guard matches.count == 1, let e = matches.first, e.isEnabled, !e.isSecure,
                  e.frame?.isEmpty == false else { return nil }
            return e
        }

        func read(_ e: UIElementSnapshot) -> String? {
            if role == "AXStaticText" {
                guard let v = VisibleOperands.read(e)?.value,
                      !numberSource || IntentParser.match(v, #"^-?[0-9]{1,9}$"#) != nil else { return nil }
                return v
            }
            if role == "AXRow" { return e.parent?.raw ?? "" }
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
    private var changes: [Change]
    private var panel: [NaturalEditPlan.Edit]?
    private var visibleBeforePanel: Set<ElementID> = []
    private var transfer: NaturalEditPlan.Transfer?
    private var app: AppIdentity?
    private var window: WindowSnapshot?
    private var original: [UIElementSnapshot] = []
    private var written: Set<ElementID> = []
    private var opened = false
    private var menu: ElementID?
    private static let lossless = ["FLAC", "ALAC"]
    private var navigated = false
    private var deferred = false
    private var invalid = false
    private struct EntryReceipt: Sendable {
        let button: ElementID
        let original: UIElementSnapshot
        let expected: String
    }
    private var receipts: [EntryReceipt] = []

    init(checked edits: [NaturalEditPlan.Edit], initial: DesktopState) {
        settings = false
        natural = true
        changes = Self.resolve(edits, in: initial) ?? []
        invalid = changes.isEmpty
        app = initial.frontmostApp
        window = initial.focusedWindow
        bind(initial)
    }

    init?(schedule: SchedulePair, initial: DesktopState) {
        guard !schedule.needsTiming, initial.frontmostApp?.bundleID == "test.opendive.planner" else { return nil }
        self.init(entries: schedule.entries, initial: initial)
    }

    init?(entries: [SchedulePair.Entry], initial: DesktopState) {
        var edits: [NaturalEditPlan.Edit] = []
        for entry in entries {
            guard let day = entry.day, let time = entry.time, !entry.approximate else { return nil }
            edits += [.field(entry.kind + " time", day + " " + time), .field(entry.kind + " label", entry.label),
                      .press("Save " + entry.kind)]
        }
        self.init(checked: edits, initial: initial)
        guard !invalid, original.count == entries.count * 3, original.allSatisfy({ $0.role == "AXButton" || $0.value == "" }) else { return nil }
        for (i, entry) in entries.enumerated() {
            let name = "Saved " + entry.kind
            guard let e = ControlBinding(name: name).resolve(in: initial), e.role == "AXStaticText", e.value == "",
                  e.displayName == name else { return nil }
            receipts.append(.init(button: original[3*i+2].id, original: e,
                                  expected: changes[3*i].value + " · " + changes[3*i+1].value))
        }
    }

    init?(_ text: String, initial: DesktopState) {
        if let plan = Self.parse(text) {
            settings = plan.settings
            changes = plan.changes
            natural = false
        } else if let plan = NaturalEditPlan(text) {
            settings = false
            natural = true
            if case .append(_, let text) = plan.edits.first { suffix = text }
            switch plan.edits.first {
            case .panel(let label):
                panel = Array(plan.edits.dropFirst())
                visibleBeforePanel = Set(initial.elements.map(\.id))
                changes = Self.resolve([.press(label)], in: initial) ?? []
            case .transfer(let route):
                transfer = route
                if let source = Self.reading(route.source, in: initial), route.render(source.value) != nil,
                   initial.frontmostApp?.name.caseInsensitiveCompare(route.app) != .orderedSame {
                    changes = [source]
                } else { changes = [] }
            default: changes = Self.resolve(plan.edits, in: initial) ?? []
            }
            invalid = changes.isEmpty
        } else { return nil }
        app = initial.frontmostApp
        window = initial.focusedWindow
        bind(initial)
    }

    private static func reading(_ label: String, in state: DesktopState, numeric: Bool = false) -> Change? {
        var source = Change(role: "AXStaticText", label: label, value: "", protected: true, numberSource: numeric)
        guard let e = source.control(in: state), let value = source.read(e) else { return nil }
        source.value = value
        return source
    }

    /// Bind an entire visible stage before any write. Navigation and app
    /// activation are the only boundaries where a fresh stage can be bound.
    private static func resolve(_ edits: [NaturalEditPlan.Edit], in state: DesktopState) -> [Change]? {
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
        func qualified(_ name: String) -> UIElementSnapshot? {
            ControlBinding(name: name).resolve(in: state)
        }
        func number(_ label: String) -> Change? { reading(label, in: state, numeric: true) }
        func field(_ label: String, _ value: String) -> Change? {
            guard let e = target(label), ["AXTextField", "AXTextArea"].contains(e.role),
                  e.actions.contains("AXSetValue"), let old = e.value, !SecretHeuristics.containsSecret(old) else { return nil }
            return Change(role: e.role, label: label, value: value)
        }
        for item in edits {
            let start = result.count
            var requested: String?
            switch item {
            case .scope(let app):
                guard result.isEmpty else { return nil }
                if let app {
                    guard state.frontmostApp?.name.caseInsensitiveCompare(app) == .orderedSame else { return nil }
                } else {
                    guard state.focusedWindow?.title.caseInsensitiveCompare("Settings") == .orderedSame else { return nil }
                }
            case .flag(let label, let on):
                requested = label
                guard let e = qualified(label), ["AXCheckBox", "AXSwitch"].contains(e.role),
                      e.actions.contains("AXPress") else { return nil }
                result.append(Change(role: e.role, label: e.displayName, value: on ? "1" : "0"))
            case .panel, .transfer: return nil
            case .require(let label, let expected):
                guard let e = target(label), ["AXTextField", "AXPopUpButton"].contains(e.role),
                      let old = e.value, old.caseInsensitiveCompare(expected) == .orderedSame else { return nil }
                result.append(Change(role: e.role, label: label, value: old, protected: true))
            case .transform(let from, let to, let factor, let offset):
                guard let source = number(from), let n = Int(source.value), n >= 0, n * factor + offset >= 0,
                      target(to)?.value == "", let change = field(to, String(n * factor + offset)) else { return nil }
                result += [source, change]
            case .series(let count, let terms):
                let ranges = state.elements.compactMap { e -> String? in
                    guard e.pid == state.frontmostApp?.pid, e.window == 0, let label = VisibleOperands.read(e)?.label,
                          IntentParser.match(label, #"^[a-z][0-9]+ to [a-z][0-9]+$"#) != nil else { return nil }
                    return label
                }
                guard ranges.count == 1, let label = ranges.first, let source = reading(label, in: state),
                      terms == nil || terms == source.value.components(separatedBy: ",").count,
                      let cells = VisibleOperands.series(label, source.value, count: count) else { return nil }
                result.append(source)
                for (name, value) in cells {
                    guard target(name)?.value == "", let change = field(name, value) else { return nil }
                    result.append(change)
                }
            case .losslessCodec:
                guard let e = target("Codec"), e.role == "AXPopUpButton", e.actions.contains("AXPress"),
                      let old = e.value else { return nil }
                if lossless.contains(old.uppercased()) {
                    result.append(Change(role: e.role, label: "Codec", value: old, protected: true))
                } else {
                    result.append(Change(role: e.role, label: "Codec", value: "Lossless", inspectCodec: true))
                }
            case .earliestLoan:
                guard let source = reading("Due dates", in: state), let name = VisibleOperands.earliestLoan(source.value),
                      let button = resolve([.press("Renew " + name)], in: state) else { return nil }
                result.append(source)
                result += button
            case .move(let source, let destination):
                var item = source
                if !state.elements.contains(where: { $0.window == 0 && $0.displayName.caseInsensitiveCompare(source) == .orderedSame }) {
                    item = source.replacingOccurrences(of: "(?i) (card|item)$", with: "", options: .regularExpression)
                }
                guard let row = target(item), row.role == "AXRow", let group = target(destination), group.role == "AXGroup",
                      let point = group.center, state.hitTest(point)?.id == group.id, row.parent != group.id else { return nil }
                result.append(Change(role: row.role, label: item, value: group.id.raw, destination: group))
            case .keep(let label, let expected):
                requested = label
                guard let e = qualified(label), ["AXCheckBox", "AXSwitch", "AXTextField", "AXTextArea", "AXPopUpButton", "AXButton", "AXRow"].contains(e.role),
                      let value = Change(role: e.role, label: label, value: "").read(e) else { return nil }
                if let expected {
                    guard ["AXCheckBox", "AXSwitch"].contains(e.role), value == (expected ? "1" : "0") else { return nil }
                }
                result.append(Change(role: e.role, label: e.displayName, value: value, protected: true))
            case .append(let label, let suffix):
                guard let old = target(label)?.value, old.utf8.count <= 512,
                      !suffix.trimmingCharacters(in: .whitespaces).isEmpty, let change = field(label, old + suffix) else { return nil }
                if label.lowercased() == "path", edits.count > 1, case .press = edits.last {
                    guard IntentParser.match(old, #"^(/[a-z0-9_-]+)+$"#) != nil else { return nil }
                }
                result.append(change)
            case .value(let label, let value):
                requested = label
                guard let e = qualified(label) else { return nil }
                if e.role == "AXPopUpButton", e.actions.contains("AXSetValue") {
                    result.append(Change(role: e.role, label: e.displayName, value: value))
                } else if let change = field(e.displayName, value) { result.append(change) }
                else { return nil }
            case .field(let label, let value):
                requested = label
                guard let e = qualified(label), let change = field(e.displayName, value) else { return nil }
                result.append(change)
            case .measured(let label, let quantity):
                let binding = ControlBinding(name: label, measured: true)
                guard let e = binding.resolve(in: state), e.role == "AXTextField",
                      let value = quantity.render(in: e), var change = field(e.displayName, value) else { return nil }
                change.binding = binding
                change.quantity = quantity
                result.append(change)
            case .choice(let label, let value):
                requested = label
                guard let e = qualified(label), e.role == "AXPopUpButton", e.actions.contains("AXSetValue") else { return nil }
                result.append(Change(role: e.role, label: e.displayName, value: value))
            case .difference(let left, let right, let label):
                guard let a = number(left), let b = number(right), let x = Int(a.value), let y = Int(b.value),
                      let change = field(label, String(x - y)) else { return nil }
                result += [a, b, change]
            case .press(let label):
                requested = label
                guard let e = qualified(label), e.role == "AXButton", e.actions.contains("AXPress") else { return nil }
                result.append(Change(role: e.role, label: e.displayName, value: "press"))
            }
            if let requested {
                guard result.count == start + 1 else { return nil }
                result[start].binding = ControlBinding(name: requested)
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
        if let plan = AppPlan(text) { return plan.preview }
        if let pair = SchedulePair(text) {
            return pair.entries.map(\.caption) + [pair.needsTiming ? pair.question : "Practice only · check both saved entries separately"]
        }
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
        for receipt in receipts {
            let prior = receipt.original
            guard let current = ControlBinding(name: prior.displayName).resolve(in: s), current.id == prior.id,
                  current.role == prior.role, current.title == prior.title, current.parent == prior.parent,
                  current.value == (written.contains(receipt.button) ? receipt.expected : "") else { return nil }
        }
        var remaining: [(Change, UIElementSnapshot)] = []
        for (edit, prior) in zip(changes, original) {
            guard let e = edit.control(in: s), e.id == prior.id, let actual = edit.read(e) else { return nil }
            if natural {
                if let binding = edit.binding {
                    guard binding.resolve(in: s)?.id == prior.id, e.parent == prior.parent else { return nil }
                }
                let matches = s.elements.filter {
                    $0.pid == app?.pid && $0.window == 0 && $0.displayName.caseInsensitiveCompare(edit.label) == .orderedSame
                }
                guard edit.role == "AXStaticText" || matches.count == 1 else { return nil }
                if let dest = edit.destination {
                    let group = Change(role: dest.role, label: dest.displayName, value: "")
                    guard let current = group.control(in: s), current.id == dest.id else { return nil }
                    // Dropping into a group can reflow the entire list. Before
                    // input bind the point. Afterward verify the row's parent.
                    if !written.contains(e.id) {
                        guard current.frame == dest.frame, let point = current.center,
                              s.hitTest(point)?.id == dest.id else { return nil }
                    }
                } else if edit.inspectCodec {
                    guard e.actions.contains("AXPress") else { return nil }
                } else if !edit.protected && !e.actions.contains(edit.kind == .press ? "AXPress" : "AXSetValue") { return nil }
            }
            let matches = edit.quantity?.matches(e, original: prior) ??
                (natural && edit.role == "AXPopUpButton" && !edit.protected
                    ? actual.caseInsensitiveCompare(edit.value) == .orderedSame
                    : actual.utf8.elementsEqual(edit.value.utf8))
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
                if edit.inspectCodec || !matches { remaining.append((edit, e)) }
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
        if let transfer {
            guard !opened, pending(s)?.isEmpty == true else { return nil }
            return ProposedAction(kind: .activateApp(transfer.app), source: source)
        }
        guard let (edit, e) = pending(s)?.first else { return nil }
        if edit.inspectCodec {
            let items = s.elements.filter {
                $0.pid == e.pid && $0.window == e.window && $0.role == "AXMenuItem" && $0.parent == e.id
            }
            if menu == nil && items.isEmpty {
                return ProposedAction(kind: .press, target: .element(ElementRef(e)), source: source)
            }
            let options = items.filter { Self.lossless.contains($0.displayName.uppercased()) }
            guard menu == e.id, options.count == 1, let item = options.first, item.isEnabled, !item.isSecure,
                  item.frame?.isEmpty == false, item.actions.contains("AXPress") else { return nil }
            return ProposedAction(kind: .press, target: .element(ElementRef(item)), source: source)
        }
        if let point = edit.destination?.center {
            return ProposedAction(kind: .drag(to: point, modifiers: []), target: .element(ElementRef(e)), source: source)
        }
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
        if let panel, !written.isEmpty {
            guard pending(s)?.isEmpty == true, let stage = Self.resolve(panel, in: s), !stage.isEmpty else {
                return .fail(reason: "The requested panel did not open in the original window.")
            }
            changes = stage
            written.removeAll()
            self.panel = nil
            bind(s)
            invalid = invalid || original.contains { visibleBeforePanel.contains($0.id) }
        } else if let route = transfer, opened {
            guard !invalid, let destination = s.frontmostApp, destination.pid != app?.pid,
                  destination.name.caseInsensitiveCompare(route.app) == .orderedSame,
                  !RiskClassifier.shellApps.contains(destination.bundleID ?? ""),
                  !RiskClassifier.sensitiveApps.contains(destination.bundleID ?? ""),
                  let source = changes.first, let value = route.render(source.value) else {
                return .fail(reason: "Could not verify the requested destination app.")
            }
            let stage: [NaturalEditPlan.Edit] = [.field(route.field, value)] + (route.button.map { [.press($0)] } ?? [])
            changes = Self.resolve(stage, in: s) ?? []
            transfer = nil
            bind(s)
            invalid = invalid || original.first?.value != ""
        }
        if verified(s) {
            if !receipts.isEmpty { return .done(summary: "Verified both saved practice entries. No system alarms or reminders were created.") }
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

    func intactStage(_ s: DesktopState) -> Bool { pending(s) != nil }

    func verified(_ s: DesktopState) -> Bool { panel == nil && transfer == nil && pending(s)?.isEmpty == true }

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
        if case .activateApp(let destination) = expected.kind {
            guard case .activateApp(let name) = p.kind else { return false }
            return destination.caseInsensitiveCompare(name) == .orderedSame && p.target == .none
        }
        guard case .element(let ref) = expected.target else { return false }
        let id: ElementID?
        switch p.target {
        case .element(let ref): id = ref.id
        case .point(let point): id = s.hitTest(point)?.id
        case .none: id = nil
        }
        guard id == ref.id else { return false }
        // A direct, named codec assignment can also be proposed under policy
        // confirmation. Never accept arbitrary values or bypass an open menu.
        if menu == nil, case .setValue(let codec) = p.kind,
           let (change, popup) = pending(s)?.first, change.inspectCodec, popup.id == id {
            return popup.actions.contains("AXSetValue") && Self.lossless.contains(codec.uppercased())
        }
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
        if mustOpen || transfer != nil { opened = true }
        else if mustNavigate { navigated = true }
        else if later(s) != nil { deferred = true }
        else if let (edit, e) = pending(s)?.first {
            if edit.inspectCodec {
                let selected: String
                if case .setValue(let value) = p.kind {
                    selected = value
                } else if menu == nil {
                    menu = e.id
                    return
                } else if case .element(let ref) = proposal(s)?.target {
                    selected = ref.name
                } else { invalid = true; return }
                guard let index = original.firstIndex(where: { $0.id == e.id }),
                      Self.lossless.contains(selected.uppercased()) else { invalid = true; return }
                changes[index].value = selected
                changes[index].inspectCodec = false
                menu = nil
            }
            written.insert(e.id)
        }
    }
}

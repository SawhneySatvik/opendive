import Foundation

/// Task-local contract for an explicit signup. Derived from the user's instruction
/// and the first accessible form. The submit event and the receipt are separate.
struct AccountSubmission: Sendable {
    private struct Field: Sendable {
        let label: String
        let value: String
        var role: String {
            switch label {
            case "country": "AXPopUpButton"
            case "subscribe to newsletter": "AXCheckBox"
            default: "AXTextField"
            }
        }
        func matches(_ element: UIElementSnapshot) -> Bool {
            if role == "AXCheckBox" { return element.isSelected || element.value == "1" }
            return element.value?.utf8.elementsEqual(value.utf8) == true
        }
    }

    private let fields: [Field]
    private let original: [String: UIElementSnapshot]
    private let app: AppIdentity?
    private let window: WindowSnapshot?
    private var edited: Set<ElementID> = []
    private var started = false
    private var submitted = false
    private var dismissed = false
    private var waits = 0

    init?(_ instruction: String, initial: DesktopState) {
        guard instruction.utf8.count <= 1536, let fields = Self.parse(instruction) else { return nil }
        self.fields = fields
        app = initial.frontmostApp
        window = initial.focusedWindow
        var controls: [String: UIElementSnapshot] = [:]
        for field in fields {
            controls[field.label] = Self.unique(field.label, role: field.role, in: initial)
        }
        controls["create account"] = Self.unique("create account", role: "AXButton", in: initial)
        original = controls
    }

    private static func parse(_ instruction: String) -> [Field]? {
        let named = #"^create (?:an? )?account named "([^"\r\n]{1,100})" with (?:the )?email "([^"\s]{3,254})"\.?$"#
        let signup = #"^fill (?:the )?sign[ -]?up form for ([\p{L} .'\-]{1,100}) \(([^()\s]{3,254})\), country ([\p{L} '\-]{1,60})(, subscribe to (?:the )?newsletter)?, (?:then )?create (?:the )?account\.?$"#
        if let m = IntentParser.match(instruction, named) {
            return [Field(label: "name", value: m[1]), Field(label: "email", value: m[2])]
        }
        if let m = IntentParser.match(instruction, signup) {
            var fields = [Field(label: "name", value: m[1]), Field(label: "email", value: m[2]),
                          Field(label: "country", value: m[3])]
            if !m[4].isEmpty { fields.append(Field(label: "subscribe to newsletter", value: "1")) }
            return fields
        }
        guard instruction.lowercased().contains("create account") else { return nil }
        let parsed = IntentParser.parse(instruction)
        guard parsed.confidence == 1, case .activate(let target, .left, 1) = parsed.steps.last,
              target.lowercased() == "create account" else { return nil }
        var fields: [Field] = []
        for step in parsed.steps.dropLast() {
            guard case .setField(let name, let value) = step else { return nil }
            let label = name.lowercased().replacingOccurrences(of: #" field$"#, with: "", options: .regularExpression)
            guard ["name", "email", "country"].contains(label), !fields.contains(where: { $0.label == label }) else { return nil }
            fields.append(Field(label: label, value: value))
        }
        return Set(fields.map(\.label)).isSuperset(of: ["name", "email"]) ? fields : nil
    }

    private static func unique(_ label: String, role: String, in s: DesktopState) -> UIElementSnapshot? {
        let matches = s.elements.filter {
            $0.window == 0 && $0.pid == s.frontmostApp?.pid && $0.displayName.lowercased() == label && $0.role == role
        }
        guard matches.count == 1, let e = matches.first, !e.isSecure else { return nil }
        return e
    }

    private func sameWindow(_ s: DesktopState) -> Bool {
        guard let app, let window, s.accessibilityComplete, s.frontmostApp == app,
              window.appPID == app.pid, s.focusedWindow == window, s.windows.first == window,
              !s.windows.contains(where: \.isModal) else { return false }
        return true
    }

    private func hasReceipt(_ s: DesktopState) -> Bool {
        s.elements.contains { e in
            guard e.pid == app?.pid, e.window == 0, e.role == "AXStaticText", !e.isSecure else { return false }
            return ["account created", "account created successfully", "your account has been created"]
                .contains((e.value ?? e.displayName).trimmingCharacters(in: .punctuationCharacters).lowercased())
        }
    }

    /// Only defer a recognizable interruption over the original form. Never
    /// dismiss a different dialog, follow a new app, or repeat the deferral.
    private func deferral(_ s: DesktopState) -> UIElementSnapshot? {
        guard !submitted, !dismissed, started, s.accessibilityComplete,
              let window, s.frontmostApp == app, s.windows.count == 2, let top = s.focusedWindow,
              s.windows.first == top, top.appPID == app?.pid, s.windows[1].title == window.title,
              s.windows[1].windowID == window.windowID, s.windows[1].frame == window.frame,
              s.windows[1].appPID == window.appPID else { return nil }
        let label: String
        if top.title == "Software Update" && top.isModal { label = "later" }
        else if let app, top.title == "Enjoying \(app.name)?" && !top.isModal { label = "not now" }
        else { return nil }
        guard let button = Self.unique(label, role: "AXButton", in: s), button.isEnabled else { return nil }
        return button
    }

    private func pending(_ s: DesktopState) -> [(Field, UIElementSnapshot)]? {
        guard sameWindow(s), !submitted, !hasReceipt(s), original.count == fields.count + 1,
              let button = Self.unique("create account", role: "AXButton", in: s),
              button.id == original["create account"]?.id else { return nil }
        var pending: [(Field, UIElementSnapshot)] = []
        for field in fields {
            guard !field.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, field.value.utf8.count <= 512,
                  field.value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
                  !SecretHeuristics.containsSecret(field.value),
                  field.label != "email" || field.value.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil,
                  let prior = original[field.label], let e = Self.unique(field.label, role: field.role, in: s),
                  e.id == prior.id, e.isEnabled else { return nil }
            if edited.contains(e.id) {
                guard field.matches(e) else { return nil }
            } else {
                guard e.value == prior.value, e.isSelected == prior.isSelected else { return nil }
                if field.matches(e) { continue }
                guard field.role != "AXTextField" || e.value == "" else { return nil }
                pending.append((field, e))
            }
        }
        return pending
    }

    func next(_ s: DesktopState) -> StrategyStep {
        let rule = ProposalSource.deterministic(rule: "verified-signup")
        func press(_ e: UIElementSnapshot, _ note: String) -> StrategyStep {
            .act([ProposedAction(kind: .press, target: .element(ElementRef(e)), source: rule)], note: note)
        }
        func wait(_ reason: String) -> StrategyStep {
            guard waits < 2 else { return .fail(reason: reason) }
            return .act([ProposedAction(kind: .wait(seconds: waits == 0 ? 0.15 : 0.45), source: rule)],
                        note: "Waiting for the form to update.")
        }
        if submitted {
            if verified(s) { return .done(summary: "Verified the account creation receipt.") }
            guard sameWindow(s) else { return .fail(reason: "The submitted form changed windows. Check the result manually.") }
            return wait("No account creation receipt appeared. The form will not be resubmitted.")
        }
        if let button = deferral(s) {
            return .act([ProposedAction(kind: .press, target: .element(ElementRef(button)),
                                        source: .deterministic(rule: "signup-deferral"))],
                        note: "Defer the interruption and recheck the form.")
        }
        guard let changes = pending(s), let button = Self.unique("create account", role: "AXButton", in: s) else {
            return .fail(reason: "The signup fields, submission control or original form could not be verified.")
        }
        if let (field, e) = changes.first {
            if field.role == "AXCheckBox" { return press(e, "Select the requested newsletter option.") }
            return .act([ProposedAction(kind: .setValue(field.value), target: .element(ElementRef(e)), source: rule)],
                        note: "Fill and verify the requested \(field.label).")
        }
        guard button.isEnabled else { return wait("Create Account is still disabled. Review the validation errors.") }
        return press(button, "Review the verified form before submitting once.")
    }

    func canRecover(_ outcomes: [ActionOutcome], in state: DesktopState) -> Bool {
        guard deferral(state) != nil, outcomes.contains(where: { if case .stale = $0.status { true } else { false } }) else {
            return false
        }
        return outcomes.allSatisfy {
            switch $0.status { case .executed, .stale, .skipped: true; default: false }
        }
    }

    private func resolved(_ p: ActionProposal, _ s: DesktopState) -> ElementID? {
        switch p.target {
        case .element(let ref): return ref.id
        case .point(let point): return s.hitTest(point)?.id
        case .none: return nil
        }
    }

    /// Re-evaluate at execution time, including after a confirmation and for
    /// streamed actions. A point must hit the exact same known control.
    func permits(_ p: ActionProposal, in s: DesktopState) -> Bool {
        if p.kind.isReadOnly { return true }
        guard !submitted else { return false }
        let activate = p.kind == .press || p.kind == .click(button: .left, count: 1, modifiers: [])
        if let deferButton = deferral(s) {
            return activate && resolved(p, s) == deferButton.id
        }
        guard let changes = pending(s) else { return false }
        if case .typeText(let value) = p.kind {
            return changes.contains { $1.role == "AXTextField" && $1.isFocused && $0.value == value }
        }
        guard let id = resolved(p, s) else { return false }
        if id == original["create account"]?.id {
            return changes.isEmpty && activate && s.element(id)?.isEnabled == true
        }
        guard let (field, e) = changes.first(where: { $1.id == id }) else { return false }
        switch p.kind {
        case .click(.left, let count, let modifiers):
            return modifiers.isEmpty && ((e.role == "AXTextField" && (count == 1 || count == 3))
                                         || (e.role == "AXCheckBox" && count == 1))
        case .focus: return e.role == "AXTextField"
        case .setValue(let value): return e.role != "AXCheckBox" && value == field.value
        case .press: return e.role == "AXCheckBox"
        default: return false
        }
    }

    mutating func executed(_ p: ActionProposal, in s: DesktopState) {
        switch p.kind {
        case .wait: waits += 1
        case .typeText:
            if let id = s.focusedElement?.id { edited.insert(id) }
        case .focus: started = true
        case .press, .setValue, .click:
            guard let id = resolved(p, s) else { return }
            if id == original["create account"]?.id { submitted = true; waits = 0 }
            else if id == deferral(s)?.id { dismissed = true }
            else {
                started = true
                if case .click = p.kind, s.element(id)?.role == "AXTextField" { return }
                edited.insert(id)
            }
        default: break
        }
    }

    func verified(_ s: DesktopState) -> Bool {
        submitted && sameWindow(s) && hasReceipt(s)
    }
}

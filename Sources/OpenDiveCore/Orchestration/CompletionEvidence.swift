import Foundation

/// Ephemeral data for an explicitly requested numeric transfer. Never persist the
/// source display or the destination's original text in task reports or settings.
struct CalculatorTransfer: Sendable {
    private var number: String?
    private var destination: UIElementSnapshot?
    private var wrote = false

    init?(_ instruction: String) {
        let normalized = instruction.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let quantity = #"(?:the )?(?:displayed |current )?(?:total|result|number|value)"#
        let destination = #"(?:the )?(?:current |open )?note(?: body)?"#
        let forms = [
            "open calculator,? (?:and )?read \(quantity)(?: shown there)?,? (?:then )?open notes,? (?:and |then )?(?:type|enter|append|copy) (?:\(quantity)|it) (?:into|to|in) \(destination)",
            "(?:copy|append|type) \(quantity) from calculator (?:into|to|in) (?:\(destination) in )?notes",
            "(?:copy|append|type) (?:the )?calculator(?:'s|’s)? \(quantity) (?:into|to|in) (?:\(destination) in )?notes"
        ]
        guard forms.contains(where: { normalized.range(of: "^(?:please )?(?:\($0))\\.?$", options: .regularExpression) != nil }) else { return nil }
    }

    private func trustedWindow(_ s: DesktopState, _ bundle: String) -> Bool {
        guard s.accessibilityComplete, s.frontmostApp?.bundleID?.lowercased() == bundle,
              let w = s.focusedWindow, w.appPID == s.frontmostApp?.pid, !s.windows.contains(where: \.isModal) else { return false }
        return s.windows.first == w
    }

    private func display(_ s: DesktopState) -> String? {
        guard trustedWindow(s, "com.apple.calculator") else { return nil }
        let values = s.elements.compactMap { e -> String? in
            guard e.pid == s.frontmostApp?.pid, e.window == 0, !e.isSecure,
                  ["AXStaticText", "AXTextField"].contains(e.role),
                  let text = (e.value ?? e.title)?.trimmingCharacters(in: .whitespaces), text.count <= 64,
                  text.range(of: #"^[+−-]?[0-9]+(?:[., \u00a0\u202f][0-9]+)*$"#, options: .regularExpression) != nil else { return nil }
            return text
        }
        return values.count == 1 ? values.first : nil
    }

    private func body(_ s: DesktopState) -> UIElementSnapshot? {
        guard trustedWindow(s, "com.apple.notes") else { return nil }
        let candidates = s.elements.filter { $0.pid == s.frontmostApp?.pid && $0.window == 0 && $0.role == "AXTextArea" }
        guard candidates.count == 1, let e = candidates.first, !e.isSecure, e.isEnabled, e.value != nil,
              ["note body", "body", "note"].contains(e.displayName.lowercased()) else { return nil }
        return e
    }

    /// Called only on an observed screen. Fail closed on a changed amount or ambiguous display.
    mutating func observe(_ s: DesktopState) -> Bool {
        if s.frontmostApp?.matches("Calculator") == true {
            guard !wrote, let value = display(s), number == nil || number == value else { return false }
            number = value
        } else if number != nil && s.frontmostApp?.matches("Notes") == true {
            guard let e = body(s), destination == nil || destination?.id == e.id else { return false }
            if destination == nil { destination = e }
        }
        return true
    }

    var hint: String? {
        number.map { "Calculator display from this task: \($0). Preserve every character. Use type on the note body to append once. Keep the existing text." }
    }

    func next(_ s: DesktopState) -> StrategyStep {
        let source = ProposalSource.deterministic(rule: "numeric-transfer")
        if wrote { return .done(summary: "Copied the displayed value to the note.") }
        if number == nil || s.frontmostApp?.matches("Calculator") == true {
            let app = number == nil ? "Calculator" : "Notes"
            return .act([ProposedAction(kind: .activateApp(app), postconditions: [.frontmostApp(app)], source: source)],
                        note: "Open \(app) and check the current window.")
        }
        guard let number, let e = body(s), e.id == destination?.id, e.value == destination?.value else {
            return .fail(reason: "Could not identify one unchanged note body.")
        }
        return .act([ProposedAction(kind: .focus, target: .element(ElementRef(e)), source: source),
                     ProposedAction(kind: .typeText(number), source: source)], note: "Enter the displayed number once.")
    }

    /// Additional restriction after normal policy and freshness checks. Never replay a write.
    func permits(_ p: ActionProposal, in s: DesktopState) -> Bool {
        if p.kind.isReadOnly { return true }
        guard !wrote else { return false }
        if case .activateApp(let name) = p.kind {
            if number == nil { return name.lowercased() == "calculator" }
            return name.lowercased() == "notes" && number == display(s)
        }
        guard let number, let e = body(s), e.id == destination?.id, e.value == destination?.value else { return false }
        if case .typeText(let value) = p.kind { return e.isFocused && value == number }
        guard case .element(let ref) = p.target, ref.id == e.id else { return false }
        switch p.kind {
        case .focus, .press, .click(.left, 1, _): return true
        case .setValue(let value): return e.value == "" && value == number
        default: return false
        }
    }

    mutating func executed(_ kind: ActionKind) {
        switch kind { case .setValue, .typeText: wrote = true; default: break }
    }

    func verified(_ s: DesktopState) -> Bool {
        guard wrote, let number, let destination, let old = destination.value, let e = body(s),
              e.id == destination.id else { return false }
        return e.value == old + number
    }
}

/// Derive checks from unambiguous user commands only. Evaluation fixtures and model
/// claims are never inputs. More complex commands may supply explicit TaskSpec criteria.
enum CompletionEvidence {
    static func terminalConditions(_ text: String) -> [Condition] {
        let parsed = IntentParser.parse(text)
        guard parsed.confidence == 1, let last = parsed.steps.last else { return [] }
        func label(_ s: String) -> String {
            s.replacingOccurrences(of: #"(?i) (?:field|text field|checkbox)$"#, with: "", options: .regularExpression)
        }
        if case .setField = last {
            var criteria: [Condition] = []
            var seen = Set<String>()
            for step in parsed.steps.reversed() {
                guard case .setField(let field, let value) = step else { break }
                let name = label(field)
                if seen.insert(name.lowercased()).inserted {
                    criteria.append(.elementValue(ElementQuery(name: name), equals: value))
                }
            }
            return criteria
        }
        switch last {
        case .typeText(let value, .some(let field)):
            return [.elementValueContains(ElementQuery(name: label(field)), value)]
        case .toggle(let target, true) where IntentParser.appearanceOption(target) != nil:
            return [.frontmostApp("com.apple.systempreferences"),
                    .elementSelected(ElementQuery(role: "AXRadioButton", name: IntentParser.appearanceOption(target)), true)]
        case .toggle(let target, .some(let on)) where text.lowercased().contains("checkbox"):
            return [.elementSelected(ElementQuery(name: label(target)), on)]
        case .openApp(let name): return [.frontmostApp(name)]
        default: return []
        }
    }
}

/// Evidence for the explicit request to submit a search with Return. The query
/// is taken from the instruction or one named, visible source, never a fixture.
struct SearchSubmission: Sendable {
    let query: String
    let destination: String?
    let fromScreen: Bool
    private var opened = false
    private var editedField: ElementID?
    private var submittedField: ElementID?
    private var submittedApp: AppIdentity?

    init?(_ instruction: String, initial: DesktopState) {
        let parsed = IntentParser.parse(instruction)
        if parsed.confidence == 1, parsed.steps.count == 2,
           case .typeText(let text, .some(let field)) = parsed.steps[0],
           ["search", "search field", "search box"].contains(field.lowercased()),
           case .key(let key, 1) = parsed.steps[1], key.key == "return", key.modifiers.isEmpty {
            query = text
            destination = initial.frontmostApp?.name
            fromScreen = false
            return
        }
        let pattern = #"^read (?:the )?([a-z][a-z ]{0,30}?) (?:from|in) ([a-z][a-z ]{0,40}), (?:then )?open ([a-z][a-z ]{0,40}), (?:then )?search for (?:that (?:exact )?text|it) and press (?:return|enter)\.?$"#
        guard let match = IntentParser.match(instruction, pattern) else { return nil }
        destination = match[3]
        fromScreen = true
        guard initial.frontmostApp?.matches(match[2]) == true,
              initial.accessibilityComplete, !initial.windows.contains(where: \.isModal) else { query = ""; return }
        let fields = initial.elements.filter {
            $0.pid == initial.frontmostApp?.pid && $0.window == 0 && $0.displayName.caseInsensitiveCompare(match[1]) == .orderedSame
        }
        guard fields.count == 1, let field = fields.first, !field.isSecure,
              ["AXTextField", "AXStaticText"].contains(field.role), let value = field.value,
              !value.isEmpty, value.count <= 128, value.rangeOfCharacter(from: .controlCharacters) == nil else { query = ""; return }
        query = value
    }

    var hint: String? {
        fromScreen ? "Value read from the named field: \(query)" : nil
    }

    private func searchBox(_ state: DesktopState) -> UIElementSnapshot? {
        guard let destination, state.frontmostApp?.matches(destination) == true,
              state.accessibilityComplete, !state.windows.contains(where: \.isModal) else { return nil }
        let boxes = state.elements.filter {
            $0.pid == state.frontmostApp?.pid && $0.window == 0 && $0.isEnabled && $0.isEditableText &&
            ($0.role == "AXSearchField" || $0.subrole == "AXSearchField" || $0.displayName.lowercased() == "search")
        }
        return boxes.count == 1 ? boxes.first : nil
    }

    /// Only the literal, user-named read → search workflow qualifies. A model-only
    /// route still chooses its own actions under the same restrictions.
    func next(_ state: DesktopState, outcomes: [ActionOutcome]) -> StrategyStep? {
        guard fromScreen, let destination else { return nil }
        guard outcomes.allSatisfy({ $0.succeeded }) else { return .fail(reason: "A search step failed. No automatic retry.") }
        let source = ProposalSource.deterministic(rule: "exact-search")
        if submittedField != nil { return .done(summary: "Submitted the requested search.") }
        if !opened {
            return .act([ProposedAction(kind: .activateApp(destination), postconditions: [.frontmostApp(destination)],
                                        source: source)], note: "Open the requested search app.")
        }
        guard let box = searchBox(state), box.role == "AXSearchField" || box.subrole == "AXSearchField" else {
            return .fail(reason: "Could not identify one search box in the requested app.")
        }
        if editedField == nil {
            guard (box.value ?? "").isEmpty else { return .fail(reason: "The search box already contains text.") }
            let target = ActionTarget.element(ElementRef(box))
            return .act([ProposedAction(kind: .focus, target: target, source: source),
                         ProposedAction(kind: .setValue(query), target: target, source: source)],
                        note: "Enter the exact value in the empty search box.")
        }
        guard box.id == editedField, box.value == query, box.isFocused, let key = KeyCombo.parse("return") else {
            return .fail(reason: "The search box, query or focus changed before submission.")
        }
        return .act([ProposedAction(kind: .keyPress(key, repeatCount: 1), source: source)], note: "Submit the verified query.")
    }

    func permits(_ p: ActionProposal, in state: DesktopState) -> Bool {
        guard !p.kind.isReadOnly else { return true }
        guard submittedField == nil else { return false }
        if case .activateApp(let name) = p.kind {
            return fromScreen && name.lowercased() == destination?.lowercased()
        }
        guard let box = searchBox(state) else { return false }
        switch p.kind {
        case .keyPress(let key, 1):
            return key.key == "return" && key.modifiers.isEmpty && box.isFocused && box.value == query
        case .typeText(let text):
            return box.isFocused && text == query && (box.value ?? "").isEmpty
        case .focus, .press, .click(.left, 1, _), .setValue:
            guard case .element(let ref) = p.target, ref.id == box.id else { return false }
            if case .setValue(let value) = p.kind { return value == query && (box.value ?? "").isEmpty }
            return true
        default: return false
        }
    }

    mutating func executed(_ kind: ActionKind, in before: DesktopState) {
        switch kind {
        case .activateApp: opened = true
        case .typeText, .setValue: editedField = searchBox(before)?.id
        case .keyPress:
            submittedField = searchBox(before)?.id
            submittedApp = before.frontmostApp
        default: break
        }
    }

    func verified(_ state: DesktopState) -> Bool {
        guard submittedApp == state.frontmostApp, let submittedField, let box = searchBox(state) else { return false }
        return box.id == submittedField && box.value == query
    }
}

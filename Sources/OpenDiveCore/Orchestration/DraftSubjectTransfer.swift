import Foundation

/// Narrow contract for copying one visible field into a new, unsent Mail draft.
/// The value and field identities exist only for the current task. Every route,
/// including streamed model calls, must follow the same sequence.
struct DraftSubjectTransfer: Sendable {
    private enum Stage: Sendable {
        case source, inbox, composing(AppIdentity), written(AppIdentity, WindowSnapshot, ElementID)
    }
    private var stage = Stage.source
    private let field: String
    private let source: UIElementSnapshot?
    private let app: AppIdentity?

    init?(_ instruction: String, initial: DesktopState) {
        let pattern = #"^(?:please )?read (?:the )?([a-z][a-z ]{0,30}?) (?:from|in) ([a-z][a-z ]{0,40}), (?:then )?open mail, (?:then )?(?:start|create) a new (?:message|draft) and copy (?:that \1|it) into (?:the )?subject(?: field)?[.,] (?:leave it unsent|do not send(?: it)?)\.?$"#
        let compact = #"^(?:please )?copy (?:the )?([a-z][a-z ]{0,30}?) (?:from|in) ([a-z][a-z ]{0,40}?) (?:to|into) (?:the )?subject(?: field)? of a new mail (?:draft|message)(?:[.,]? and|[.,]) (?:leave it unsent|do not send(?: it)?)\.?$"#
        guard let m = IntentParser.match(instruction, pattern) ?? IntentParser.match(instruction, compact) else { return nil }
        field = m[1]
        app = initial.frontmostApp
        source = app?.matches(m[2]) == true && !RiskClassifier.sensitiveApps.contains(app?.bundleID ?? "")
            ? Self.unique(field, in: initial) : nil
    }

    private static func unique(_ label: String, in s: DesktopState) -> UIElementSnapshot? {
        guard s.accessibilityComplete, let window = s.focusedWindow, window == s.windows.first,
              window.appPID == s.frontmostApp?.pid, !s.windows.contains(where: \.isModal) else { return nil }
        let matches = s.elements.filter {
            $0.window == 0 && $0.pid == window.appPID && $0.displayName.caseInsensitiveCompare(label) == .orderedSame
        }
        guard matches.count == 1, let e = matches.first, !e.isSecure, e.isEnabled else { return nil }
        return e
    }

    private func subject(in s: DesktopState, mail: AppIdentity) -> UIElementSnapshot? {
        guard s.frontmostApp == mail, s.focusedWindow?.title == "New Message",
              s.windows.filter({ $0.title == "New Message" }).count == 1,
              let e = Self.unique("Subject", in: s), e.role == "AXTextField",
              let to = Self.unique("To", in: s), to.role == "AXTextField", to.value == "" else { return nil }
        return e
    }

    /// StrategyInput notes pass through StateRenderer.untrusted. Carry only the
    /// requested field, and only while the model can use it in the verified draft.
    var hint: String? {
        guard case .composing = stage, let value = source?.value else { return nil }
        return "Use set_value once on Subject. Exact field value from this task: \(value)"
    }

    func next(_ s: DesktopState) -> StrategyStep {
        let rule = ProposalSource.deterministic(rule: "unsent-subject")
        guard let source, ["AXTextField", "AXStaticText"].contains(source.role), let value = source.value,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.utf8.count <= 512,
              !SecretHeuristics.containsSecret(value),
              value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else {
            return .fail(reason: "Could not read one unprotected, single-line source field.")
        }
        switch stage {
        case .source:
            guard s.frontmostApp == app, let current = Self.unique(field, in: s), current.id == source.id,
                  current.role == source.role, current.value?.utf8.elementsEqual(value.utf8) == true else { return .fail(reason: "The source field changed.") }
            return .act([ProposedAction(kind: .activateApp("Mail"), postconditions: [.frontmostApp("Mail")], source: rule)],
                        note: "Open Mail to check for an existing draft.")
        case .inbox:
            guard s.frontmostApp?.bundleID == "com.apple.mail", !s.windows.contains(where: { $0.title == "New Message" }),
                  !s.elements.contains(where: { $0.role == "AXTextField" && $0.displayName.lowercased() == "subject" }),
                  let button = Self.unique("New Message", in: s), button.role == "AXButton" else {
                return .fail(reason: "Cannot safely start a new message in Mail.")
            }
            return .act([ProposedAction(kind: .press, target: .element(ElementRef(button)), source: rule)],
                        note: "Start one new message.")
        case .composing(let mail):
            guard let e = subject(in: s, mail: mail), e.value == "" else {
                return .fail(reason: "Could not verify a new draft with a blank Subject and recipient.")
            }
            return .act([ProposedAction(kind: .setValue(value), target: .element(ElementRef(e)), source: rule)],
                        note: "Copy the observed text into Subject once.")
        case .written:
            return .done(summary: "Copied the requested field to Subject and left the draft unsent.")
        }
    }

    func permits(_ p: ActionProposal, in state: DesktopState) -> Bool {
        if p.kind.isReadOnly { return true }
        guard case .act(let actions, _) = next(state), let expected = actions.first else { return false }
        if case .activateApp(let name) = p.kind, case .activateApp = expected.kind { return name.lowercased() == "mail" }
        guard case .element(let ref) = expected.target, case .element(let actual) = p.target, actual.id == ref.id else { return false }
        if case .setValue = expected.kind, case .focus = p.kind { return true }
        if case .setValue(let expectedText) = expected.kind, case .setValue(let text) = p.kind {
            return text.utf8.elementsEqual(expectedText.utf8)
        }
        return p.kind == expected.kind
    }

    mutating func executed(_ p: ActionProposal, in state: DesktopState) {
        guard let app = state.frontmostApp, let window = state.focusedWindow else { return }
        switch p.kind {
        case .activateApp: stage = .inbox
        case .press: stage = .composing(app)
        case .setValue:
            if case .element(let e) = p.target { stage = .written(app, window, e.id) }
        default: break
        }
    }

    func verified(_ s: DesktopState) -> Bool {
        guard case .written(let mail, let window, let id) = stage, s.focusedWindow == window,
              let e = subject(in: s, mail: mail), e.id == id else { return false }
        guard let value = source?.value else { return false }
        return e.value?.utf8.elementsEqual(value.utf8) == true
    }
}

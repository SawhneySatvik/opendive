import Foundation

/// An opt-in text-only planner. No state, credentials, target IDs or backend
/// cross this boundary. Proposals have no execution authority.
public protocol LocalPlanProvider: Sendable {
    func propose(_ instruction: String) async throws -> JSONValue
}

enum LocalPlan {
    static func eligible(_ task: String, state: DesktopState) -> Bool {
        guard task.utf8.count <= 320, IntentParser.match(task, #"^[a-z0-9 _,;.-]+[?]?$"#) != nil,
              IntentParser.match(task, #"\b(double|triple|multiply)\b"#) != nil,
              IntentParser.match(task, #"\b(if|unless|except|not|never|or|cancel|stop|without|instead|ignore|secret|password|token|pin|credentials|delete|pay|send|approve|submit|buy|shell|terminal)\b"#) == nil,
              !SecretHeuristics.containsSecret(task), state.accessibilityComplete, state.ocr.isEmpty,
              let window = state.focusedWindow, window.isFocused, !window.isModal,
              window == state.windows.first, window.appPID == state.frontmostApp?.pid,
              !state.elements.contains(where: { $0.window == 0 && $0.isSecure }),
              let app = state.frontmostApp?.bundleID,
              !RiskClassifier.shellApps.contains(app), !RiskClassifier.sensitiveApps.contains(app) else { return false }
        return true
    }

    /// Independently check the whole original request against the proposed
    /// ordered operations. A malformed suffix invalidates the entire response.
    static func bind(_ response: JSONValue, to request: String, initial: DesktopState) -> VerifiedEdits? {
        guard eligible(request, state: initial), case .array(let steps) = response, (1...4).contains(steps.count) else { return nil }
        let clauses = request
            .replacingOccurrences(of: #"(?i)^(?:please |(?:could|can|would) you (?:please )?)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[.?]$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)(?:,? (?:and then|then|and) |, |; |\. )"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
        guard steps.count == clauses.count else { return nil }
        var targets = Set<ElementID>()
        var edits = [NaturalEditPlan.Edit]()
        var scaled = false
        for (step, clause) in zip(steps, clauses) {
            guard case .array(let args) = step, args.count == 3, case .string(let name) = args[1],
                  IntentParser.match(name, #"^[a-z][a-z0-9_-]*(?: [a-z0-9_-]+){0,3}$"#) != nil,
                  clause.contains(name), let e = ControlBinding(name: name).resolve(in: initial),
                  e.displayName.caseInsensitiveCompare(name) == .orderedSame, targets.insert(e.id).inserted else { return nil }
            let label = NSRegularExpression.escapedPattern(for: name)
            func whole(_ regex: String) -> Bool { IntentParser.match(clause, "^" + regex + "$") != nil }
            switch (args[0], args[2]) {
            case (.string("scale"), .number(let factor)):
                guard let multiplier = Int(exactly: factor), (2...9).contains(multiplier),
                      e.role == "AXTextField", let old = e.value, IntentParser.match(old, #"^(0|[1-9][0-9]{0,7})$"#) != nil,
                      let n = Int(old), whole("multiply (?:the )?" + label + " by \(multiplier)") ||
                        (multiplier == 2 && whole("double (?:the )?" + label)) ||
                        (multiplier == 3 && whole("triple (?:the )?" + label)) else { return nil }
                edits.append(.field(e.displayName, String(n * multiplier)))
                scaled = true
            case (.string("toggle"), .bool(let enabled)):
                let verb = enabled ? "enable" : "disable"
                let state = enabled ? "on" : "off"
                guard ["AXCheckBox", "AXSwitch"].contains(e.role),
                      whole("(?:\(verb)|(?:turn|switch) \(state)) (?:the )?" + label) ||
                      whole("(?:switch|turn) (?:the )?" + label + " " + state) else { return nil }
                edits.append(.flag(e.displayName, enabled))
            default: return nil
            }
        }
        guard scaled else { return nil }
        return VerifiedEdits(checked: edits, initial: initial)
    }
}

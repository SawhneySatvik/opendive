import Foundation

public struct ElementQuery: Codable, Sendable, Hashable, CustomStringConvertible {
    public var role: String?
    public var name: String?
    public var nameContains: String?
    public var identifier: String?

    public init(role: String? = nil, name: String? = nil, nameContains: String? = nil, identifier: String? = nil) {
        self.role = role
        self.name = name
        self.nameContains = nameContains
        self.identifier = identifier
    }

    public func matches(_ e: UIElementSnapshot) -> Bool {
        if let r = role, r.caseInsensitiveCompare(e.role) != .orderedSame { return false }
        if let n = name, n.caseInsensitiveCompare(e.displayName) != .orderedSame { return false }
        if let c = nameContains, !e.displayName.localizedCaseInsensitiveContains(c) { return false }
        if let i = identifier, i != e.identifier { return false }
        return true
    }

    public var description: String {
        [role.map { "role=\($0)" }, name.map { "name=\"\($0)\"" }, nameContains.map { "name~\"\($0)\"" },
         identifier.map { "id=\($0)" }].compactMap { $0 }.joined(separator: " ")
    }
}

/// Machine-checkable statements about desktop state, used as action pre/postconditions
/// and as task-level success criteria.
public enum Condition: Codable, Sendable, Hashable {
    case frontmostApp(String)
    case elementExists(ElementQuery)
    case elementAbsent(ElementQuery)
    case elementValue(ElementQuery, equals: String)
    case elementValueContains(ElementQuery, String)
    case elementSelected(ElementQuery, Bool)
    case focusedElementEditable
    case textVisible(String)
    case windowTitleContains(String)
    case screenChanged
}

public enum ConditionResult: String, Codable, Sendable { case satisfied, unsatisfied, unknown }

public enum ConditionEvaluator {
    /// Evaluates a condition against a desktop state. `screenChanged` needs the pre-action state.
    public static func evaluate(_ c: Condition, in s: DesktopState, before: DesktopState? = nil) -> ConditionResult {
        switch c {
        case .frontmostApp(let q):
            guard let app = s.frontmostApp else { return .unknown }
            return app.matches(q) || app.name.localizedCaseInsensitiveContains(q) ? .satisfied : .unsatisfied
        case .elementExists(let q):
            return s.elements.contains(where: q.matches) ? .satisfied : (s.accessibilityComplete ? .unsatisfied : .unknown)
        case .elementAbsent(let q):
            return s.elements.contains(where: q.matches) ? .unsatisfied : (s.accessibilityComplete ? .satisfied : .unknown)
        case .elementValue(let q, let v):
            let matches = s.elements.filter(q.matches)
            guard matches.count == 1, let e = matches.first, !e.isSecure else { return .unknown }
            guard let observed = e.value else { return .unknown }
            return observed == v ? .satisfied : .unsatisfied
        case .elementValueContains(let q, let v):
            let matches = s.elements.filter(q.matches)
            guard matches.count == 1, let e = matches.first, !e.isSecure else { return .unknown }
            guard let observed = e.value else { return .unknown }
            return observed.localizedCaseInsensitiveContains(v) ? .satisfied : .unsatisfied
        case .elementSelected(let q, let want):
            let matches = s.elements.filter(q.matches)
            guard matches.count == 1, let e = matches.first, !e.isSecure else { return .unknown }
            let on = e.isSelected || e.value == "1" || e.value?.lowercased() == "true"
            return on == want ? .satisfied : .unsatisfied
        case .focusedElementEditable:
            guard let f = s.focusedElement else { return .unknown }
            return f.isEditableText ? .satisfied : .unsatisfied
        case .textVisible(let t):
            return s.visibleText.contains { $0.localizedCaseInsensitiveContains(t) } ? .satisfied : .unsatisfied
        case .windowTitleContains(let t):
            guard let w = s.focusedWindow else { return .unknown }
            return w.title.localizedCaseInsensitiveContains(t) ? .satisfied : .unsatisfied
        case .screenChanged:
            guard let b = before else { return .unknown }
            if b.semanticFingerprint != s.semanticFingerprint { return .satisfied }
            if let f0 = b.frame, let f1 = s.frame, f0.perceptualHash != f1.perceptualHash { return .satisfied }
            return .unsatisfied
        }
    }

    public static func evaluateAll(_ cs: [Condition], in s: DesktopState, before: DesktopState? = nil) -> ConditionResult {
        var sawUnknown = false
        for c in cs {
            switch evaluate(c, in: s, before: before) {
            case .unsatisfied: return .unsatisfied
            case .unknown: sawUnknown = true
            case .satisfied: break
            }
        }
        return sawUnknown ? .unknown : .satisfied
    }
}

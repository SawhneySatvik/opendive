import Foundation
import Synchronization
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// An ungrounded, structured interpretation of one instruction clause.
public enum IntentStep: Codable, Sendable, Hashable {
    case openApp(String)
    case activate(target: String, button: MouseButton, count: Int)
    case typeText(String, into: String?)
    case setField(field: String, value: String)
    case key(KeyCombo, repeatCount: Int)
    case scroll(direction: String, amount: Int, target: String?)
    case toggle(target: String, on: Bool?)
    case wait(Double)
    case drag(source: String, destination: String)
    case stop
}

public struct ParsedInstruction: Codable, Sendable, Hashable {
    public var steps: [IntentStep]
    /// 1.0 = every clause parsed by a strict rule; 0 = at least one clause not understood.
    public var confidence: Double
    public var unparsedClauses: [String]
    public var clauses: [String]

    var needsAppNames: Bool {
        confidence == 1 && steps.contains { if case .openApp = $0 { return true }; return false }
    }
}

/// Rule-based parser for short, unambiguous commands ("open Notes", "click Save",
/// "type "hello" into Name then press cmd+s"). Anything it does not fully understand gets
/// confidence 0 and is routed to a model. Used for the zero-model fast path and for speculative
/// interpretation of partial speech.
public enum IntentParser {
    static let shortcutLexicon: [String: String] = [
        "save": "cmd+s", "save the document": "cmd+s", "save the file": "cmd+s", "save it": "cmd+s",
        "undo": "cmd+z", "redo": "cmd+shift+z", "copy": "cmd+c", "cut": "cmd+x", "paste": "cmd+v",
        "select all": "cmd+a", "bold": "cmd+b", "make it bold": "cmd+b", "italic": "cmd+i", "underline": "cmd+u",
        "new tab": "cmd+t", "new window": "cmd+n", "new document": "cmd+n", "close tab": "cmd+w", "close window": "cmd+w",
        "close the window": "cmd+w", "find": "cmd+f", "go back": "cmd+[", "go forward": "cmd+]", "reload": "cmd+r",
        "refresh": "cmd+r", "zoom in": "cmd+=", "zoom out": "cmd+-", "minimize": "cmd+m", "hide": "cmd+h",
    ]

    static let quotePairs: [(Character, Character)] = [("\"", "\""), ("“", "”"), ("'", "'"), ("‘", "’")]

    /// Splits on sequencing words while protecting quoted text.
    public static func clauses(_ text: String) -> [String] {
        var protected = text
        var stash: [String] = []
        // Replace quoted spans with placeholders.
        let pattern = #"\"[^\"]*\"|“[^”]*”|(?<![\p{L}\d])'[^']*'(?![\p{L}\d])|‘[^’]*’"#
        while let r = protected.range(of: pattern, options: .regularExpression) {
            stash.append(String(protected[r]))
            protected.replaceSubrange(r, with: "§\(stash.count - 1)§")
        }
        let separators = "\\s*(?:,\\s*and then|,\\s*then|;|\\band then\\b|\\bthen\\b|\\bafter that\\b|\\bfinally\\b|\\.\\s+)\\s*"
        var parts = protected.replacingOccurrences(of: separators, with: "\u{1}", options: [.regularExpression, .caseInsensitive])
            .split(separator: "\u{1}").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,.")) }.filter { !$0.isEmpty }
        // Split on commas when the next piece starts with a verb ("open Mail, click New, set To to …").
        parts = parts.flatMap { p -> [String] in
            var out: [String] = []
            for piece in p.components(separatedBy: ",") {
                let t = piece.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "^and\\s+", with: "", options: [.regularExpression, .caseInsensitive])
                if out.isEmpty || !startsWithVerb(t) { out.isEmpty ? out.append(t) : (out[out.count - 1] += "," + piece) } else { out.append(t) }
            }
            return out.filter { !$0.isEmpty }
        }
        // Split on " and " only between two verb-initial clauses ("open notes and type hi").
        parts = parts.flatMap { p -> [String] in
            let sub = p.replacingOccurrences(of: #"(?i)\s+and\s+"#, with: "\u{1}", options: .regularExpression)
                .components(separatedBy: "\u{1}")
            if sub.count > 1, sub.allSatisfy({ startsWithVerb($0) }) { return sub }
            return [p]
        }
        return parts.map { part in
            var s = part
            for (i, q) in stash.enumerated() { s = s.replacingOccurrences(of: "§\(i)§", with: q) }
            return s
        }
    }

    static let verbs = ["open", "launch", "start", "switch", "go", "click", "press", "tap", "hit", "select", "choose",
                        "pick", "type", "enter", "write", "input", "set", "change", "fill", "check", "uncheck", "tick",
                        "untick", "enable", "disable", "turn", "toggle", "scroll", "wait", "double", "right", "stop",
                        "cancel", "save", "undo", "redo", "copy", "paste", "cut", "close", "find", "reload", "refresh",
                        "activate", "bold", "italic", "underline", "make", "new", "zoom", "minimize", "hide", "focus", "drag",
                        // Recognized for clause splitting even though rules may not handle them:
                        "create", "add", "send", "move", "delete", "remove", "search", "navigate", "rename", "compose", "reply",
                        "forward", "buy", "purchase", "order", "download", "upload", "install", "quit", "show", "sort", "archive",
                        "empty", "share", "print", "play", "pause", "log", "sign", "mute", "unmute", "keep", "leave", "append", "export",
                        "preserve", "ensure", "maintain", "retain", "adjust", "flip", "deactivate", "do", "never"]

    static func startsWithVerb(_ s: String) -> Bool {
        let first = s.trimmingCharacters(in: .whitespaces).lowercased().split(separator: " ").first.map(String.init) ?? ""
        return verbs.contains(first)
    }

    static func unquote(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        for (o, c) in quotePairs where t.count >= 2 && t.first == o && t.last == c { t = String(t.dropFirst().dropLast()) }
        return t
    }

    /// Compiled patterns are cached: compiling dominates parse time otherwise.
    private static let regexCache = Mutex<[String: NSRegularExpression]>([:])
    static func regex(_ pattern: String) -> NSRegularExpression? {
        if let r = regexCache.withLock({ $0[pattern] }) { return r }
        guard let r = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        regexCache.withLock { $0[pattern] = r }
        return r
    }

    static func match(_ s: String, _ pattern: String) -> [String]? {
        guard let re = regex(pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    /// Preview conditional steps without turning them into speculative input events.
    public static func verifiedEditPreview(_ text: String) -> [String]? { VerifiedEdits.preview(text) }

    public static func parse(_ text: String) -> ParsedInstruction {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^(?:can|could|would) you (?:please )?"#, with: "", options: .regularExpression)
        let cs = clauses(cleaned)
        var steps: [IntentStep] = []
        var unparsed: [String] = []
        for c in cs {
            if let s = parseClause(c) { steps.append(contentsOf: s) } else { unparsed.append(c) }
        }
        let conf: Double = cs.isEmpty || !unparsed.isEmpty ? 0 : (steps.isEmpty ? 0 : 1)
        return ParsedInstruction(steps: steps, confidence: conf, unparsedClauses: unparsed, clauses: cs)
    }

    static let quoted = "[\"“'‘](.+?)[\"”'’]"

    public static func parseClause(_ raw: String) -> [IntentStep]? {
        guard let steps = parseClauseRaw(raw) else { return nil }
        var out: [IntentStep] = []
        for step in steps {
            switch step {
            case .activate(let t, let b, let n):
                let (target, app) = splitAppSuffix(normalizeTarget(t))
                if let app { out.append(.openApp(app)) }
                out.append(.activate(target: target, button: b, count: n))
            case .toggle(let t, let on):
                let (target, app) = splitAppSuffix(normalizeTarget(t))
                if let app { out.append(.openApp(app)) }
                out.append(.toggle(target: target, on: on))
            case .typeText(let x, let f): out.append(.typeText(x, into: f.map(normalizeTarget)))
            case .setField(let f, let v): out.append(.setField(field: normalizeTarget(f), value: v))
            case .drag(let a, let b): out.append(.drag(source: normalizeTarget(a), destination: normalizeTarget(b)))
            default: out.append(step)
            }
        }
        // Plausibility: a rule match whose target reads like several requests is a misparse;
        // report it as not understood so a model (or the user) handles it.
        for step in out where !plausible(step) { _ = step; return nil }
        return out
    }

    /// "Dark Mode in System Settings" → ("Dark Mode", "System Settings").
    static func splitAppSuffix(_ t: String) -> (String, String?) {
        // Case-sensitive: an app name is capitalized ("in System Settings", not "in the dialog").
        guard let re = try? NSRegularExpression(pattern: "^(.+?)\\s+in\\s+([A-Z][\\w.]*(?:\\s+[A-Z][\\w.]*){0,2})(?:\\s+app)?$"),
              let m = re.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) else { return (t, nil) }
        let ns = t as NSString
        return (ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2)))
    }

    static func plausible(_ s: IntentStep) -> Bool {
        func targetOK(_ t: String) -> Bool {
            let words = t.split(separator: " ")
            return !t.isEmpty && words.count <= 7 && !t.lowercased().contains(" and ") &&
                match(t, #"\b(?:without|unless|except|while|preserve|keeping|leaving|never|instead|do not|don['’]t)\b"#) == nil
        }
        switch s {
        case .openApp(let a): return targetOK(a) && a.split(separator: " ").count <= 4
        case .activate(let t, _, _): return targetOK(t)
        case .toggle(let t, _): return targetOK(t)
        case .setField(let f, let v):
            let quoted = v.hasPrefix("\"") || v.hasPrefix("“")
            // A balanced quoted value was unwrapped by parseClauseRaw. A leftover
            // opening quote can mean the next instruction was absorbed into the field.
            return targetOK(f) && !quoted && !v.lowercased().contains(" and ")
        case .typeText(_, let f): return f.map(targetOK) ?? true
        case .drag(let a, let b): return targetOK(a) && targetOK(b)
        default: return true
        }
    }

    /// "the row named Chapter 3" → "Chapter 3 row" (name first, role hint last).
    static func normalizeTarget(_ t: String) -> String {
        if let m = match(t, "^(?:the\\s+)?([a-z ]+?)\\s+(?:named|called|labell?ed|titled)\\s+(.+)$") { return "\(unquote(m[2])) \(m[1])" }
        return unquote(t)
    }

    static func appearanceOption(_ target: String) -> String? {
        match(target, #"^(light|dark|auto) appearance$"#)?[1]
    }

    static func parseClauseRaw(_ raw: String) -> [IntentStep]? {
        let c = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!,?")).replacingOccurrences(of: "^(?:please|now|and)\\s+", with: "", options: [.regularExpression, .caseInsensitive])
        let lower = c.lowercased()
        if lower.isEmpty { return nil }
        if ["stop", "cancel", "halt", "abort", "never mind", "nevermind", "stop it", "stop now"].contains(lower) { return [.stop] }
        if let k = shortcutLexicon[lower], let combo = KeyCombo.parse(k) { return [.key(combo, repeatCount: 1)] }

        if let m = match(c, #"^(?:(?:switch|go) to (?:the )?)?(next|previous|prev) tab$"#) {
            let mods: [KeyModifier] = m[1].lowercased() == "next" ? [.control] : [.control, .shift]
            return [.key(KeyCombo(key: "tab", modifiers: mods), repeatCount: 1)]
        }
        if let m = match(c, #"^(?:switch|go) to tab ([1-8])$"#) {
            return [.key(KeyCombo(key: m[1], modifiers: [.command]), repeatCount: 1)]
        }
        if let m = match(c, #"^(?:open|launch|start) (?:the )?app(?:lication)? (.+)$"#) {
            return [.openApp(unquote(m[1]))]
        }
        if let m = match(c, #"^(?:set|switch|change) (?:the )?appearance to (light|dark|auto)(?: mode)?$"#) {
            return [.toggle(target: "\(m[1]) appearance", on: true)]
        }
        if let m = match(c, #"^scroll (?:to (?:the )?)?(top|bottom)$"#) {
            return [.key(KeyCombo(key: m[1].lowercased() == "top" ? "home" : "end"), repeatCount: 1)]
        }
        if let m = match(c, #"^scroll (up|down) (?:a |one )?page$"#) {
            return [.key(KeyCombo(key: m[1].lowercased() == "up" ? "pageup" : "pagedown"), repeatCount: 1)]
        }
        if let m = match(c, #"^search(?: for)? (.+)$"#) {
            let (query, app) = splitAppSuffix(m[1])
            guard !unquote(query).isEmpty, !query.lowercased().contains(" and ") else { return nil }
            // Only fill a visible, named search control. Never submit a possibly unrelated field.
            return (app.map { [.openApp($0)] } ?? []) + [.setField(field: "Search", value: unquote(query))]
        }

        if let m = match(c, "^wait(?:\\s+for)?\\s+(\\d+(?:\\.\\d+)?)\\s*(?:s|sec|secs|seconds?)?$") { return [.wait(Double(m[1]) ?? 1)] }
        if let m = match(c, "^scroll\\s+(up|down|left|right)(?:\\s+(\\d+)(?:\\s+times)?)?(?:\\s+(?:in|on)\\s+(?:the\\s+)?(.+))?$") {
            return [.scroll(direction: m[1].lowercased(), amount: Int(m[2]) ?? 5, target: m[3].isEmpty ? nil : m[3])]
        }
        // type "X" into Y  |  type X into Y  |  type "X"
        if let m = match(c, "^(?:type|enter|write|input)\\s+\(quoted)(?:\\s+(?:in|into|in the|into the)\\s+(?:the\\s+)?(.+?))?$") {
            return [.typeText(m[1], into: m[2].isEmpty ? nil : unquote(m[2]))]
        }
        if let m = match(c, "^(?:type|write)\\s+(.+?)\\s+(?:in|into)\\s+(?:the\\s+)?(.+)$") {
            return [.typeText(unquote(m[1]), into: unquote(m[2]))]
        }
        if let m = match(c, "^(?:type|write)\\s+(.+)$") { return [.typeText(unquote(m[1]), into: nil)] }
        if let m = match(c, "^(?:set|change)\\s+(?:the\\s+)?(.+?)\\s+(?:to|as)\\s+(.+)$") {
            if m[2].range(of: #"^["“][^"”]*["”]\s*\S+"#, options: .regularExpression) != nil { return nil }
            return [.setField(field: unquote(m[1]), value: unquote(m[2]))]
        }
        if let m = match(c, "^(?:fill in|fill|enter)\\s+(?:the\\s+)?(.+?)\\s+with\\s+(.+)$") {
            if m[2].range(of: #"^["“][^"”]*["”]\s*\S+"#, options: .regularExpression) != nil { return nil }
            return [.setField(field: unquote(m[1]), value: unquote(m[2]))]
        }
        if let m = match(c, #"^(?:turn|switch) (?:the )?(.+?) (on|off)$"#),
           !m[1].lowercased().hasPrefix("on "), !m[1].lowercased().hasPrefix("off ") {
            return [.toggle(target: unquote(m[1]), on: m[2].lowercased() == "on")]
        }
        if let m = match(c, "^(?:check|tick|enable|turn on|switch on)\\s+(?:the\\s+)?(.+)$") { return [.toggle(target: unquote(m[1]), on: true)] }
        if let m = match(c, "^(?:uncheck|untick|disable|turn off|switch off)\\s+(?:the\\s+)?(.+)$") { return [.toggle(target: unquote(m[1]), on: false)] }
        if let m = match(c, "^toggle\\s+(?:the\\s+)?(.+)$") { return [.toggle(target: unquote(m[1]), on: nil)] }
        if let m = match(c, "^(?:open|launch|start|switch to|activate)\\s+(?:the\\s+)?(.+?)(?:\\s+app(?:lication)?)?$") {
            return [.openApp(unquote(m[1]))]
        }
        if let m = match(c, "^drag\\s+(?:the\\s+)?(.+?)\\s+(?:into|onto|to|over)\\s+(?:the\\s+)?(.+)$") {
            return [.drag(source: unquote(m[1]), destination: unquote(m[2]))]
        }
        if let m = match(c, "^(?:double[- ]?click|double[- ]?tap)\\s+(?:on\\s+)?(?:the\\s+)?(.+)$") {
            return [.activate(target: unquote(m[1]), button: .left, count: 2)]
        }
        if let m = match(c, "^(?:right[- ]?click)\\s+(?:on\\s+)?(?:the\\s+)?(.+)$") {
            return [.activate(target: unquote(m[1]), button: .right, count: 1)]
        }
        if let m = match(c, "^(?:press|hit)\\s+(.+?)(?:\\s+(\\d+)\\s+times)?$") {
            let keyText = m[1].replacingOccurrences(of: "^(?:the\\s+)?", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s+key$", with: "", options: [.regularExpression, .caseInsensitive])
            let looksLikeKey = keyText.contains("+") || KeyCombo.namedKeys.contains(KeyCombo.normalizeKey(keyText)) || keyText.count == 1
                || KeyCombo.keyAliases[keyText.lowercased()] != nil
            if looksLikeKey, let combo = KeyCombo.parse(keyText), combo.isValid {
                return [.key(combo, repeatCount: Int(m[2]) ?? 1)]
            }
        }
        if let m = match(c, "^(?:click|press|tap|hit|select|choose|pick|go to|focus)\\s+(?:on\\s+)?(?:the\\s+)?(.+)$") {
            return [.activate(target: unquote(m[1]), button: .left, count: 1)]
        }
        return nil
    }
}

/// A grounded action produced by a strategy before the orchestrator stamps identity, generation
/// and observation version onto it.
public struct ProposedAction: Sendable, Hashable {
    public var kind: ActionKind
    public var target: ActionTarget
    public var rationale: String
    public var confidence: Double
    public var claimedRisk: RiskLevel?
    public var postconditions: [Condition]
    public var callID: String?
    public var source: ProposalSource

    public init(kind: ActionKind, target: ActionTarget = .none, rationale: String = "", confidence: Double = 1,
                claimedRisk: RiskLevel? = nil, postconditions: [Condition] = [], callID: String? = nil,
                source: ProposalSource) {
        self.kind = kind
        self.target = target
        self.rationale = rationale
        self.confidence = confidence
        self.claimedRisk = claimedRisk
        self.postconditions = postconditions
        self.callID = callID
        self.source = source
    }
}

public struct GroundingResult: Sendable, Hashable {
    public var actions: [ProposedAction]
    public var confidence: Double
    public var note: String
}

/// Grounds parsed intent steps against the current desktop state with no model involvement.
public enum DeterministicGrounder {
    public static func ground(_ step: IntentStep, state: DesktopState, knownApps: [String],
                              minScore: Double = 0.72, minMargin: Double = 0.08) -> GroundingResult? {
        let src = ProposalSource.deterministic(rule: "intent-parser")
        func find(_ phrase: String, roles: [String]? = nil) -> ElementMatch? {
            guard let m = ElementMatcher.bestMatch(for: phrase, in: state.elements, roles: roles),
                  m.score >= minScore, m.margin >= minMargin || (m.score >= 0.97 && m.margin > 0) else { return nil }
            return m
        }
        func conf(_ m: ElementMatch) -> Double { min(1, m.score * min(1, 0.6 + m.margin * 2)) }
        func query(_ e: UIElementSnapshot) -> ElementQuery { ElementQuery(role: e.role, name: e.displayName.isEmpty ? nil : e.displayName) }

        switch step {
        case .stop:
            return nil
        case .wait(let s):
            return GroundingResult(actions: [ProposedAction(kind: .wait(seconds: s), source: src)], confidence: 1, note: "wait")
        case .key(let combo, let n):
            return GroundingResult(actions: [ProposedAction(kind: .keyPress(combo, repeatCount: n), rationale: "key \(combo)", source: src)],
                                   confidence: 1, note: "key")
        case .openApp(let name):
            let candidates = knownApps.filter { $0.lowercased().hasPrefix(name.lowercased()) && name.count >= 3 }
            if let app = knownApps.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
                ?? (candidates.count == 1 ? candidates.first : nil) {
                return GroundingResult(actions: [ProposedAction(kind: .activateApp(app), rationale: "open \(app)",
                                                                postconditions: [.frontmostApp(app)], source: src)],
                                       confidence: 1, note: "app")
            }
            // Ambiguous app names must not fall through to an unrelated UI hit.
            guard candidates.isEmpty else { return nil }
            // "open the File menu" → treat as activating an element.
            return ground(.activate(target: name, button: .left, count: 1), state: state, knownApps: knownApps, minScore: minScore, minMargin: minMargin)
        case .activate(let target, let button, let count):
            guard let m = find(target) else { return nil }
            let e = m.element
            let useAX = button == .left && count == 1 && e.actions.contains("AXPress") && !e.isEditableText
            let kind: ActionKind = useAX ? .press : .click(button: button, count: count, modifiers: [])
            let tgt: ActionTarget = .element(ElementRef(e))
            var post: [Condition] = [.screenChanged]
            if e.role == "AXCheckBox" || e.role == "AXSwitch" { post = [] }
            return GroundingResult(actions: [ProposedAction(kind: kind, target: tgt, rationale: "\(m.reason) match \"\(e.displayName)\" (\(e.role))",
                                                            confidence: conf(m), postconditions: post, source: src)],
                                   confidence: conf(m), note: "activate")
        case .typeText(let text, let field):
            if let field {
                guard let m = find(field, roles: ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXCell"]) else { return nil }
                let e = m.element
                let empty = (e.value ?? "").isEmpty
                if empty && e.actions.contains("AXSetValue") || empty && e.isEditableText {
                    // Focus first so that follow-up keys ("press return") go to this field, as with typing.
                    return GroundingResult(actions: [ProposedAction(kind: .focus, target: .element(ElementRef(e)), rationale: "focus \"\(e.displayName)\"",
                                                                    confidence: conf(m), source: src),
                                                     ProposedAction(kind: .setValue(text), target: .element(ElementRef(e)),
                                                                    rationale: "set empty field \"\(e.displayName)\"", confidence: conf(m),
                                                                    postconditions: [.elementValue(query(e), equals: text)], source: src)],
                                           confidence: conf(m), note: "set-empty")
                }
                return GroundingResult(actions: [
                    ProposedAction(kind: .focus, target: .element(ElementRef(e)), rationale: "focus \"\(e.displayName)\"", confidence: conf(m), source: src),
                    ProposedAction(kind: .typeText(text), target: .none, rationale: "type", confidence: conf(m),
                                   postconditions: [.elementValueContains(query(e), text)], source: src),
                ], confidence: conf(m), note: "focus+type")
            }
            guard let f = state.focusedElement, f.isEditableText else { return nil }
            return GroundingResult(actions: [ProposedAction(kind: .typeText(text), rationale: "type into focused \(f.role)",
                                                            postconditions: [.elementValueContains(query(f), text)], source: src)],
                                   confidence: 0.9, note: "type-focused")
        case .setField(let field, let value):
            if ElementMatcher.normalize(field) == "search" {
                // An app can contain both a search box and a text field with a similar
                // name. Never rely on fuzzy ranking to decide where a query belongs.
                let boxes = state.elements.filter { element in
                    guard element.isEditableText, element.isEnabled, !element.isSecure,
                          let frame = element.frame, !frame.isEmpty else { return false }
                    if element.role == "AXSearchField" || element.subrole == "AXSearchField" { return true }
                    return [element.title, element.label, element.placeholder].compactMap { $0 }
                        .contains { ElementMatcher.normalize($0) == "search" }
                }
                guard boxes.count == 1, let box = boxes.first else { return nil }
                let edit = ProposedAction(kind: .setValue(value), target: .element(ElementRef(box)),
                                          rationale: "Fill the visible search box", confidence: 1,
                                          postconditions: [.elementValue(query(box), equals: value)], source: src)
                return GroundingResult(actions: [edit], confidence: 1, note: "search")
            }
            guard let m = find(field, roles: ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXCell", "AXPopUpButton", "AXSlider"]) else { return nil }
            let e = m.element
            return GroundingResult(actions: [ProposedAction(kind: .setValue(value), target: .element(ElementRef(e)),
                                                            rationale: "set \"\(e.displayName)\"", confidence: conf(m),
                                                            postconditions: [.elementValue(query(e), equals: value)], source: src)],
                                   confidence: conf(m), note: "set")
        case .toggle(let target, let on):
            if let name = IntentParser.appearanceOption(target), on == true {
                guard state.frontmostApp?.bundleID == "com.apple.systempreferences",
                      state.accessibilityComplete, state.focusedWindow?.title == "Appearance",
                      state.windows.first == state.focusedWindow, !state.windows.contains(where: \.isModal) else { return nil }
                let q = ElementQuery(role: "AXRadioButton", name: name)
                let controls = state.elements.filter(q.matches)
                guard controls.count == 1, let e = controls.first, e.isEnabled, !e.isSecure,
                      e.pid == state.frontmostApp?.pid, e.window == 0 else { return nil }
                let press = ProposedAction(kind: .press, target: .element(ElementRef(e)),
                                           postconditions: [.elementSelected(q, true)], source: src)
                return GroundingResult(actions: e.isSelected || e.value == "1" ? [] : [press], confidence: 1, note: "appearance")
            }
            guard let m = find(target, roles: ["AXCheckBox", "AXSwitch", "AXRadioButton"]) else { return nil }
            let e = m.element
            let isOn = e.isSelected || e.value == "1"
            if let want = on, want == isOn {
                return GroundingResult(actions: [], confidence: conf(m), note: "already \(want ? "on" : "off")")
            }
            return GroundingResult(actions: [ProposedAction(kind: .press, target: .element(ElementRef(e)),
                                                            rationale: "toggle \"\(e.displayName)\"", confidence: conf(m),
                                                            postconditions: on.map { [.elementSelected(query(e), $0)] } ?? [], source: src)],
                                   confidence: conf(m), note: "toggle")
        case .drag(let source, let destination):
            // Prefer a whole label such as "Field guide" over treating "Field"
            // as a role hint. Do not redirect an exact but ineligible match.
            func dragMatch(_ name: String) -> ElementMatch? {
                let exact = state.elements.filter { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
                if exact.isEmpty { return find(name) }
                guard exact.count == 1, let e = exact.first, e.isEnabled, !e.isSecure,
                      e.pid == state.frontmostApp?.pid, e.window == 0, e.frame?.isEmpty == false else { return nil }
                return ElementMatch(element: e, score: 1, margin: 1, reason: "exact label")
            }
            guard let a = dragMatch(source), let b = dragMatch(destination), let to = b.element.center, a.element.id != b.element.id else { return nil }
            return GroundingResult(actions: [ProposedAction(kind: .drag(to: to, modifiers: []), target: .element(ElementRef(a.element)),
                                                            rationale: "drag \"\(a.element.displayName)\" onto \"\(b.element.displayName)\"",
                                                            confidence: min(conf(a), conf(b)), postconditions: [.screenChanged], source: src)],
                                   confidence: min(conf(a), conf(b)), note: "drag")
        case .scroll(let dir, let amount, let target):
            var point = state.focusedWindow.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            if let t = target {
                guard let center = find(t)?.element.center else { return nil }
                point = center
            }
            let (dx, dy): (Int, Int) = switch dir {
            case "up": (0, -amount)
            case "left": (-amount, 0)
            case "right": (amount, 0)
            default: (0, amount)
            }
            return GroundingResult(actions: [ProposedAction(kind: .scroll(dx: dx, dy: dy, modifiers: []),
                                                            target: point.map { .point($0) } ?? .none, rationale: "scroll \(dir)", source: src)],
                                   confidence: 0.95, note: "scroll")
        }
    }
}

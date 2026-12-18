import Foundation

/// Bounded language with explicit observation boundaries. Parsed without any UI input so the review
/// can show scope and exceptions before the first observation. Unknown clauses
/// invalidate the entire interpretation. No operation holds an authorized action.
struct NaturalEditPlan: Sendable {
    enum Edit: Sendable {
        case flag(String, Bool)
        case scope(String?)
        case keep(String, Bool?)
        case append(String, String)
        case field(String, String)
        case measured(String, MeasuredAmount)
        case value(String, String)
        case choice(String, String)
        case difference(String, String, String)
        case press(String)
        case panel(String)
        case require(String, String)
        case transform(String, String, factor: Int, offset: Int)
        case series(Int, terms: Int? = nil)
        case earliestLoan
        case losslessCodec
        case move(String, String)
        case transfer(Transfer)

        var preview: String {
            switch self {
            case .scope(let app): return app.map { "Require \($0) in front" } ?? "Require the Settings panel"
            case .flag(let name, let on): return "Turn \(on ? "on" : "off") \(name)"
            case .keep(let name, let on): return "Keep \(name) " + (on.map { $0 ? "on" : "off" } ?? "unchanged")
            case .append(let name, let text): return "Append “\(text)” to \(name)"
            case .measured(let label, let quantity): return "Set \(label) to \(quantity.amount) \(quantity.unit) after checking the displayed unit"
            case .field(let name, let value), .choice(let name, let value), .value(let name, let value): return "Set \(name) to “\(value)”"
            case .difference(let a, let b, let name): return "Enter \(a) minus \(b) in \(name)"
            case .panel(let name): return "Open \(name) and check the newly visible controls"
            case .require(let name, let value): return "Require \(name) to stay at \(value)"
            case .transform(let from, let to, let factor, let offset): return "Set \(to) to \(from) × \(factor) + \(offset)"
            case .series(let count, let terms):
                let source = terms.map { " from \($0) terms" } ?? ""
                return "Continue a constant-step series\(source) into \(count) empty cells"
            case .losslessCodec: return "Check Codec for a single FLAC or ALAC option"
            case .earliestLoan: return "Renew only the unique earliest loan in the displayed month"
            case .move(let from, let to): return "Move \(from) into \(to)"
            case .transfer(let transfer): return transfer.preview
            case .press(let name): return "Press \(name) once"
            }
        }
    }

    let edits: [Edit]
    var preview: [String] { edits.map(\.preview) + ["Recheck the requested controls in the target window"] }

    init?(_ raw: String) {
        guard raw.utf8.count <= 1024, raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let text = raw.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?i)^(?:please |(?:can|could|would) you (?:please )?)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[.?!]$"#, with: "", options: .regularExpression)
        let request = text.replacingOccurrences(of: #"(?i)^(?:help me |i want you to )"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\. can you help me$"#, with: "", options: .regularExpression)
        guard let plan = Self.preference(request) ?? Self.workflow(request) ?? Self.interpret(request) ?? Self.composed(request) ?? Self.requestedState(request), !plan.isEmpty else { return nil }
        edits = plan
    }

    private static func interpret(_ text: String) -> [Edit]? {
        // A label never absorbs punctuation, an exception, or another command.
        let label = #"([a-z][a-z0-9_-]*(?: (?!and |then |without |except |or |but |unless |if )[a-z0-9_-]+){0,3}?)"#
        func match(_ pattern: String) -> [String]? { IntentParser.match(text, "^" + pattern + "$") }
        if let m = match(#"(?:subtract|deduct) (?:the )?(?:(?:displayed|visible) )?"# + label +
                         #" from (?:the )?(?:(?:displayed|visible) )?"# + label +
                         #",? (?:and |then )(?:enter|put|write) (?:the )?(?:remainder|result|difference) (?:in|into) (?:the )?"# + label) {
            return [.difference(m[2], m[1], m[3])]
        }
        // Match paired delimiters. Keep the contents byte-for-byte, including leading spaces.
        let literal = #"(?:\"([^\"]+)\"|'([^']+)'|“([^”]+)”|‘([^’]+)’)"#
        if let m = match(#"(?:append|add) (?:the (?:text|credit|suffix) )?"# + literal +
                         #" (?:to|onto) (?:the )?(?:existing )?"# + label +
                         #"(?:(?:,? (?:leaving|keeping)|[.] keep) (?:the )?"# + label + #" (?:unchanged|as it is))?"#) {
            guard let value = m[1...4].first(where: { !$0.isEmpty }) else { return nil }
            return [.append(m[5], value)] + (m[6].isEmpty ? [] : [.keep(m[6], nil)])
        }
        if let m = match(#"(?:type|write|append) "# + literal + #" (?:into|in|to) (?:the )?"# + label +
                         #",? (?:and leave (?:it|the text|the message) unsent|without (?:posting|sending)(?: it)?)"#) {
            guard let value = m[1...4].first(where: { !$0.isEmpty }) else { return nil }
            return [.append(m[5], value)]
        }
        if let m = match(#"append (/[a-z0-9_-]+(?:/[a-z0-9_-]+)*) to (?:the )?(?:existing )?path,? (?:then |and )(?:go there|press go)"#) {
            return [.append("Path", m[1]), .press("Go")]
        }
        if let m = match(#"(silence|mute|disable|enable|unmute) (reminders|alerts|notifications) for (?:this|the) "# + label +
                         #" without changing (?:the )?"# + label + #" defaults?"#) {
            let on = ["enable", "unmute"].contains(m[1].lowercased())
            return [.flag(m[3] + " " + m[2], on), .keep(m[4] + " " + m[2], nil)]
        }
        if let m = match(#"(follow|watch) (?:this|the) "# + label +
                         #" without (?:following|watching) (?:the )?(?:entire |whole )?"# + label) {
            return [.flag("Watch " + m[2], true), .keep("Watch " + m[3], false)]
        }
        if let m = match(#"mark (?:the )?(first|second|third|fourth|fifth) ([a-z]+) (?:complete|done),? (?:keeping|and keep) \2 (one|two|three|four|five) (?:open|incomplete)"#) {
            let numbers = ["first":1, "second":2, "third":3, "fourth":4, "fifth":5, "one":1, "two":2, "three":3, "four":4, "five":5]
            guard let a = numbers[m[1].lowercased()], let b = numbers[m[3].lowercased()], a != b else { return nil }
            return [.flag("\(m[2]) \(a)", true), .keep("\(m[2]) \(b)", false)]
        }
        if let m = match(#"(?:loop|repeat) (bars|measures|frames) ([1-9][0-9]{0,5}) (?:through|to) ([1-9][0-9]{0,5})"#),
           let first = Int(m[2]), let last = Int(m[3]), first < last {
            let unit = m[1].dropLast()
            return [.field("Start \(unit)", m[2]), .field("End \(unit)", m[3]), .flag("Loop", true)]
        }
        if let m = match(#"unlock (?:the )?proportions before (?:setting|resizing) (?:the )?(?:canvas|image) to ([1-9][0-9]{0,4}) (?:by|x|×) ([1-9][0-9]{0,4}),? (?:then|and) apply"#) {
            return [.flag("Lock proportions", false), .field("Width", m[1]), .field("Height", m[2]), .press("Apply")]
        }
        if let m = match(#"(?:rotate|turn) (?:the )?(?:image|photo|selection) (?:a quarter turn|90 degrees) (clockwise|counterclockwise|anticlockwise)"#) {
            return [.press(m[1].lowercased() == "clockwise" ? "Rotate right" : "Rotate left")]
        }

        if let m = match(#"group (?:the )?(?:visible )?(?:files|items|rows) by "# + label + #"(?:[.] keep|,? (?:and keep|keeping)) "# + label + #" first"#) {
            return [.choice("Group by", m[1]), .keep(m[2] + " first", true)]
        }
        if let m = match(#"sort (rows|items) by (?:the )?"# + label + #" (?:from )?(largest to smallest|smallest to largest|ascending|descending) (?:without sorting|excluding) (?:the )?header"#) {
            let ascending = ["ascending", "smallest to largest"].contains(m[3].lowercased())
            return [.choice("Sort column", m[2]), .choice("Order", ascending ? "Ascending" : "Descending"),
                    .keep("Include header", false), .press("Sort " + m[1])]
        }

        // Compose independently requested edits, with an optional final button.
        // Keep the existing grammar for simple turn-on / turn-off commands.
        let parts = IntentParser.clauses(text)
        guard (1...5).contains(parts.count) else { return nil }
        var plan: [Edit] = []
        var muteContext = false
        var isNatural = false
        for (i, part) in parts.enumerated() {
            func clause(_ pattern: String) -> [String]? { IntentParser.match(part, "^" + pattern + "$") }
            // A control named Mute can itself be the subject of a state
            // description. Do not absorb "should be off" into the channel name.
            if let m = clause(#"(mute|unmute) (?:the )?"# + label),
               IntentParser.match(part, #"\b(?:should be|must be|needs to be|set to|at) (?:on|off|enabled|disabled|checked|unchecked)$"#) == nil {
                muteContext = true
                isNatural = true
                plan.append(.flag("Mute " + m[2], m[1].lowercased() == "mute"))
            } else if let m = clause(#"(?:keep|leave) (?:the )?"# + label + #" (unchanged|as it is|off|on|hidden|visible)"#) {
                let state = m[2].lowercased()
                let display = ["visible", "hidden"].contains(state)
                let value: Bool? = ["unchanged", "as it is"].contains(state) ? nil : ["on", "visible"].contains(state)
                let prefix = display ? "Show " : muteContext ? "Mute " : ""
                isNatural = true
                plan.append(.keep(prefix + m[1], value))
            } else if let m = clause(#"(enable|disable|turn on|turn off|switch on|switch off) (?:the )?"# + label) {
                let target = ["revision tracking": "Track changes", "automatic acceptance": "Accept changes automatically"][m[2].lowercased()]
                isNatural = isNatural || target != nil
                plan.append(.flag(target ?? m[2], ["enable", "turn on", "switch on"].contains(m[1].lowercased())))
            } else if let m = clause(#"(?:choose|select|pick) "# + label + #" for (?:the )?"# + label) {
                isNatural = true
                plan.append(.choice(m[2], m[1]))
            } else if let m = clause(#"(export|save) (?:a )?copy"#), i == parts.count - 1, !plan.isEmpty {
                plan.append(.press(m[1] + " copy"))
            } else if let m = clause(#"(?:click|tap|press) (?:the )?"# + label), i == parts.count - 1, !plan.isEmpty {
                plan.append(.press(m[1]))
            } else { return nil }
        }
        guard isNatural, plan.contains(where: {
            switch $0 { case .keep, .press: false; default: true }
        }) else { return nil }
        return plan
    }
}

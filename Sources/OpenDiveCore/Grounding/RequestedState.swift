import Foundation

/// Interpret the whole request before observing the screen. Descriptions of
/// desired state and imperative clauses can share a plan. No fuzzy UI matches.
extension NaturalEditPlan {
    private static let name = #"((?!(?:it|that|this|these|those|either|something|everything|anything|them)\b)[a-z][a-z0-9_-]*(?: (?!and\b|then\b|or\b|if\b|but\b|except\b|unless\b|without\b|instead\b|before\b|after\b|not\b)[a-z0-9_-]+){0,3}?)"#
    private static let number = #"(-?[0-9]{1,9}(?:\.[0-9]{1,4})?)"#

    static func requestedState(_ raw: String) -> [Edit]? {
        // Do not clean up quoted data, undo a restriction or salvage a prefix.
        guard !raw.contains("“"), !raw.contains("\""), !raw.contains("‘"),
              IntentParser.match(raw, #"\b(?:maybe|perhaps|either|unless|except|instead|cancel|abort|nevermind|never mind|or|if)\b"#) == nil else { return nil }
        let text = raw.replacingOccurrences(of: #"(?i)^(?:i (?:want|need|would like)|i['’]d like) (?:to )?"#,
                                           with: "", options: .regularExpression)
            .replacingOccurrences(of: #" +"#, with: " ", options: .regularExpression)
        if let edits = pairedRequest(text) { return edits }
        let parts = text.replacingOccurrences(of: #"(?i)(?:,? (?:and then|then|and|but|before you|before we) |, |; |\. )"#,
                                               with: "\n", options: .regularExpression).components(separatedBy: "\n")
        guard (1...5).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var edits = [Edit]()
        var novel = false
        for (index, part) in parts.enumerated() {
            func match(_ expression: String) -> [String]? { IntentParser.match(part, "^" + expression + "$") }
            let join = #" (?:should be|must be|needs to be|should read|set to|at) "#
            if let m = match(#"(?:show )?prices (?:with tax (included|excluded)|(?:including|excluding) tax)"#) {
                edits.append(.flag("Include tax", m[1].lowercased() == "included" || part.lowercased().hasSuffix("including tax")))
            } else if match(#"(?:show )?only (?:items|products) (?:in stock|that are available)"#) != nil {
                edits.append(.flag("Show unavailable", false))
            } else if let m = match(name + join + #"(on|off|enabled|disabled|checked|unchecked)"#) {
                edits.append(.flag(m[1], ["on", "enabled", "checked"].contains(m[2].lowercased())))
            } else if let m = match(name + join + "(?:" + number + "|" + name + ")") {
                edits.append(.value(m[1], m[2].isEmpty ? m[3] : m[2]))
            } else if let m = match("(?:use |put )?" + name + " (?:as|for) " + name), part.lowercased().hasPrefix("use ") || index > 0 {
                edits.append(.value(m[2], m[1]))
            } else if let m = match(#"(?:relocate|move|drag|put) (?:the )?"# + name + #" (?:into|to|onto|under) "# + name) {
                guard m[1].lowercased() != m[2].lowercased(),
                      parts.count > 1 || !part.lowercased().hasPrefix("drag ") else { return nil }
                edits.append(.move(m[1], m[2]))
            } else if let m = match(#"(?:enable|disable|turn on|turn off|switch on|switch off) (?:the )?"# + name) {
                let verb = part.lowercased()
                edits.append(.flag(m[1], verb.hasPrefix("enable ") || verb.hasPrefix("turn on ") || verb.hasPrefix("switch on ")))
                if text == raw && !raw.lowercased().contains(" before you ") && !raw.lowercased().contains(" before we ") { continue }
            } else if let m = match(#"(?:keep|leave|preserve) (?:the )?"# + name + #" (?:unchanged|as is|as it is|the same)"#) {
                edits.append(.keep(m[1], nil))
                continue
            } else if let m = match(#"(?:press|tap|hit|click) (?:the )?"# + name),
                      index == parts.count - 1, !edits.isEmpty {
                edits.append(.press(m[1]))
                continue
            } else { return nil }
            novel = true
        }
        return novel && !edits.isEmpty ? edits : nil
    }

    /// Pair domain operations with their prerequisites. Either order is allowed
    /// for a preservation clause. Every other step retains the requested order.
    private static func pairedRequest(_ text: String) -> [Edit]? {
        func match(_ expression: String) -> [String]? { IntentParser.match(text, "^" + expression + "$") }
        let link = #"(?:,? (?:and then |then |and )|\. |; |, )"#
        let city = #"(?:(?:keep|leave) (?:my |the )?(?:home|primary) city (?:as|at) "# + name +
                   "|(?:keep|leave) " + name + #" as (?:my |the )?(?:primary|home) city)"#
        let clock = #"(?:add|enable|show|turn on) (?:a |the )?(?:another|second|secondary) (?:clock|time zone) (?:for|in) "# + name
        func zone(_ primary: String, _ secondary: String) -> [Edit]? {
            guard primary.lowercased() != secondary.lowercased() else { return nil }
            return [.require("Primary city", primary), .flag("Second time zone", true), .choice("Secondary city", secondary)]
        }
        if let m = match(city + link + clock) { return zone(m[1].isEmpty ? m[2] : m[1], m[3]) }
        if let m = match(clock + link + city) { return zone(m[2].isEmpty ? m[3] : m[2], m[1]) }

        if let m = match(#"(?:watch|follow) (?:this|the) "# + name + #" only"# + link +
                         #"(?:do not|don['’]t) (?:follow|watch) (?:the |this )?"# + name),
           m[1].lowercased() != m[2].lowercased() {
            return [.flag("Watch " + m[1], true), .keep("Watch " + m[2], false)]
        }
        let swap = #"(?:go back the other way\. )?(?:swap|reverse|switch|exchange) (?:the |my )?(?:endpoints|stations|route|start and end stations|origin and destination)"#
        let hold = #"(?:(?:keep|preserve|retain) (?:my |the )?(?:departure time|departure|start time)(?: the same| unchanged)?|without changing (?:when I leave|(?:my |the )?departure time))"#
        if match(swap + "(?:" + link + "| )" + hold) != nil || match(hold + link + swap) != nil {
            return [.keep("Departure", nil), .press("Swap stations")]
        }
        let avoidOrder = #"(?:\. |,? )(?:(?:stop before|without) (?:ordering|placing an order|buying|buying anything)|(?:do not|don['’]t) (?:order anything|place an order))"#
        let methods = #"(?:delivery|shipping) (?:options|methods)"#
        let versus = #"compare (?:the )?"# + name + #" (?:versus|vs\.?|with|to) "# + name + #" for (?:delivery|shipping)"#
        let ordered = "compare " + methods + " with " + name + " first and " + name + " second"
        let between = #"for (?:delivery|shipping),? (?:show|tell) (?:me )?(?:the )?differences? between "# + name + " and " + name
        if let m = match(versus + avoidOrder) ?? match(ordered + avoidOrder) ?? match(between + avoidOrder),
           m[1].lowercased() != m[2].lowercased() {
            return [.choice("First method", m[1].capitalized), .choice("Second method", m[2].capitalized), .press("Compare")]
        }

        let sequence = #"(?:number pattern|numeric pattern|series|sequence|progression)"#
        let howMany = #"(?:a )?(pair|one|two|three|four|[1-4])(?: of)?"#
        if let m = match(#"(?:fill|complete) (?:the )?next "# + howMany + #" (?:blank |empty )?cells? by (?:continuing|extending|carrying on) (?:the )?"# + sequence)
            ?? match(#"(?:extend|continue) (?:the )?"# + sequence + #" (?:by|for|into|in) (?:the next |another )?"# + howMany + #" (?:blank |empty )?cells?"#),
           let n = m[1].lowercased() == "pair" ? 2 : count(m[1]) {
            return [.series(n)]
        }
        let sync = #"(?:sync|synchroni[sz]e|(?:hit|press|click|tap) sync)"#
        let rate = #"(?:the )?(?:current |displayed )?(?:bpm|tempo)(?: shown here)?"#
        if let m = match("multiply " + rate + #" by ([2-9])"# + link + sync), let factor = Int(m[1]) {
            return [.transform("BPM now", "Tempo", factor: factor, offset: 0), .press("Sync")]
        }
        if let m = match(#"(?:use|set) (twice|three times) "# + rate + #" (?:for|as) (?:the )?tempo"# + link + sync) {
            return [.transform("BPM now", "Tempo", factor: m[1].lowercased() == "twice" ? 2 : 3, offset: 0), .press("Sync")]
        }
        if let m = match("(?:in|into) " + name + #",? (?:put|write|enter) "# + name + " minus " + name) {
            return [.difference(m[2], m[3], m[1])]
        }
        if let m = match(#"(?:repeat|loop) (?:the section )?from (bar|measure|frame) ([1-9][0-9]{0,5}) (?:through|to) (?:\1 )?([1-9][0-9]{0,5})"#),
           let start = Int(m[2]), let end = Int(m[3]), start < end {
            return [.field("Start " + m[1], m[2]), .field("End " + m[1], m[3]), .flag("Loop", true)]
        }
        let square = #"(?:a )?(?:square|1:1) crop"#
        let centered = #"(?:(?:with the subject in the cent(?:er|re))|cent(?:er|r)ed on (?:the )?subject)"#
        if match("apply " + square + " " + centered) != nil ||
            match("(?:make|create) " + square + link + #"cent(?:er|re) (?:it|the crop) on (?:the )?subject"# + link + #"apply (?:it|the crop)"#) != nil {
            return [.panel("Crop"), .choice("Aspect", "1:1"), .press("Center on subject"), .press("Apply crop")]
        }
        if let m = match(#"(?:rotate|turn) (?:the )?(?:picture|photo|image|selection) (?:90 degrees|a quarter turn) to (?:the )?(left|right)"#) {
            return [.press("Rotate " + m[1])]
        }
        return nil
    }
}

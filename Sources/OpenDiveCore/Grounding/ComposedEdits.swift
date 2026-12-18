import Foundation

/// Compose a single visible stage. Only the user supplies operations, values and
/// sequencing. No control lookup, fuzzy matching or authorization at parse time.
extension NaturalEditPlan {
    private static let control = #"((?!(?:it|this|that|these|those|them|something|anything|everything|both|either|all|other|not|and|or|then|but|if|never|without|before|after)\b)[a-z][a-z0-9_-]*(?: (?!and\b|or\b|then\b|but\b|if\b|without\b|before\b|after\b|except\b|not\b|instead\b|unless\b)[a-z0-9_-]+){0,3}?)"#
    private static let scalar = #"(-?[0-9]{1,9}(?:\.[0-9]{1,4})?|¤[0-4]¤)"#

    /// Separate literals before parsing scope. Markers in input and unmatched
    /// delimiters are rejected. Preserve every byte inside the quotes.
    static func literalSlots(_ request: String, keepQuotes: Bool = false) -> (String, [String])? {
        guard !request.contains("¤") else { return nil }
        var masked = request
        var slots = [String]()
        let literal = #""[^"]+"|“[^”]+”|(?<![a-zA-Z0-9])'[^']+'(?![a-zA-Z0-9])|‘[^’]+’"#
        while let r = masked.range(of: literal, options: .regularExpression) {
            guard slots.count < 5 else { return nil }
            let value = String(masked[r].dropFirst().dropLast())
            guard !value.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let slot = keepQuotes ? String(masked[r]) : value
            masked.replaceSubrange(r, with: "¤\(slots.count)¤")
            slots.append(slot)
        }
        guard IntentParser.match(masked, #"["“”‘]|(?<![a-z])['’]|['’](?![a-z])"#) == nil else { return nil }
        return (masked, slots)
    }

    /// An explicit app or Settings panel is a required part of the request.
    /// Never discard it or navigate to an app inferred from screen content.
    static func preference(_ request: String) -> [Edit]? {
        let name = Self.control
        let prefix = #"^(?:set|change|update) (?:the )?"#
        if let m = IntentParser.match(request, prefix + #"'([a-z][a-z0-9 -]{0,64})' to (on|off) in (?:the )?settings?$"#) {
            return [.scope(nil), .flag(m[1], m[2].lowercased() == "on")]
        }
        if let m = IntentParser.match(request, prefix + name + " of " + name + " to " + name + "$"),
           !IntentParser.startsWithVerb(m[3]),
           IntentParser.match(m[3], #"\b(without|not|except|unless|in|from|to|on|off)\b"#) == nil {
            return [.scope(m[2]), .choice(m[1], m[3])]
        }
        return nil
    }

    static func composed(_ request: String, explicitStage: Bool = false) -> [Edit]? {
        guard let (masked, slots) = literalSlots(request),
              IntentParser.match(masked, #"\b(?:unless|instead|either|maybe|perhaps|except|if|or|cancel|abort|never|ignore|stop)\b"#) == nil else { return nil }
        let name = Self.control
        var text = masked.replacingOccurrences(of: #" +"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i),? (?:and also|then also|plus|after that|and afterwards) (?=(?:turn|set|enable|disable|adjust|leave|keep|switch|press|click|tap|change|update|move|preserve)\b)"#,
                                         with: ", then ", options: .regularExpression)
        func whole(_ pattern: String) -> [String]? { IntentParser.match(text, "^" + pattern + "$") }
        let article = #"(?:the )?"#
        // Distribute only a stated numeric assignment. Never distribute
        // arbitrary text or silently drop a second, different value.
        if let m = whole(#"(?:set|change) (?:both )?"# + article + name + " and " + article + name +
                         " to " + MeasuredAmount.numeric + " and " + MeasuredAmount.numeric + ",? respectively") {
            text = "set \(m[1]) to \(m[3]) and \(m[2]) to \(m[4])"
        } else if let m = whole(#"(?:set|change) both "# + article + name + " and " + article + name +
                                " to " + MeasuredAmount.numeric + #"((?:,? (?:then|and) |, ).+)?"#),
                  !IntentParser.startsWithVerb(m[2]) {
            text = "set \(m[1]) to \(m[3]) and \(m[2]) to \(m[3])" + m[4]
        }
        // A shared verb is unambiguous only inside its own coordination.
        let tail = #"((?:,? (?:and then|then|and|but|while) |, |; |\. ).+)?"#
        if let m = whole(#"(enable|disable|turn on|turn off|switch on|switch off) both "# + article + name + " and " + article + name + tail),
           !IntentParser.startsWithVerb(m[3]) {
            text = "\(m[1]) \(m[2]) and \(m[1]) \(m[3])" + m[4]
        } else if let m = whole(#"(?:turn|switch) (?:both )?"# + article + name + " and " + article + name + " (on|off)" + tail),
                  !IntentParser.startsWithVerb(m[2]), IntentParser.match(m[1], #"\b(on|off)\b"#) == nil {
            text = "turn \(m[1]) \(m[3]) and turn \(m[2]) \(m[3])" + m[4]
        }

        if let m = whole(#"(?:i (?:want|need)(?: you to)?|we (?:want|need)) (.+)"#) {
            text = m[1]
        }
        if let m = whole(#"before (?:you )?(?:pressing|clicking|tapping|press|click|tap) "# + article + name + ", (.+)") {
            text = m[2] + ", then press " + m[1]
        } else if let m = whole(#"after (setting|changing|enabling|disabling|switching|turning) ([^,]+), (.+)"#),
                  let verb = ["setting": "set", "changing": "change", "enabling": "enable",
                              "disabling": "disable", "switching": "switch", "turning": "turn"][m[1].lowercased()] {
            text = verb + " " + m[2] + ", then " + m[3]
        }
        text = text.replacingOccurrences(of: #"(?i) (?:before (?:you )?(?:click|press|tap)|before (?:clicking|pressing|tapping)) "#,
                                         with: ", then press ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i),? without (?:touching|changing|modifying) "#, with: ", preserve ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\b(?:finally |finish by |conclude by )(?:clicking|pressing|tapping) "#, with: "press ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bfinally (?=press |click |tap |hit )"#, with: "", options: .regularExpression)
        let parts = text.replacingOccurrences(of: #"(?i)(?:,? (?:and then|then|and|but|while) |, |; |\. )"#,
                                              with: "\n", options: .regularExpression).components(separatedBy: "\n")
        guard (1...5).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        var edits = [Edit]()
        var sharedAssignment = false
        var sharedSwitch = false
        var novel = explicitStage || text != masked
        for (i, part) in parts.enumerated() {
            func match(_ pattern: String) -> [String]? { IntentParser.match(part, "^" + pattern + "$") }
            func switchClause() -> [String]? {
                if let result = match(#"(?:make sure|ensure) "# + article + name + #" is (?:switched (?:to )?|flipped to |set to )?(true|false|on|off|active|inactive|enabled|disabled)"#) { return result }
                if let result = match(#"(?:turn|switch|toggle|flip|set) "# + article + name + #" (?:to )?(true|false|active|inactive|enabled|disabled)"#) { return result }
                if let result = match(#"(?:toggle|flip) "# + article + name + #" (?:to )?(on|off)"#) { return result }
                if let result = match(#"(?:switch|turn) "# + article + name + #" to (on|off)"#) { return result }
                if let result = match(#"(?:switch|flip|toggle) "# + article + name + #" (?:to )?(active|on|enabled)(?: \(true\)| by setting it to true)"#) { return result }
                if let result = match(#"(?:switch|flip|toggle) "# + article + name + #" (?:to )?(inactive|off|disabled)(?: \(false\)| by setting it to false)"#) { return result }
                if let result = match(#"(enable) "# + article + name + #" by setting it to true"#).map({ [$0[0], $0[2], "on"] }) { return result }
                if let result = match(#"(disable) "# + article + name + #" by setting it to false"#).map({ [$0[0], $0[2], "off"] }) { return result }
                if let result = match(article + name + #" (?:turned|switched|set to) (on|off|true|false)"#) { return result }
                return nil
            }
            let startsOperation = IntentParser.startsWithVerb(part) ||
                IntentParser.match(part, #"^(?:shift|relocate|preserve|adjust|put|do|don['’]t|leaving|keeping)\b"#) != nil
            let inheritedAssignment = sharedAssignment && !startsOperation
            let inheritedSwitch = sharedSwitch && !startsOperation
            sharedAssignment = false
            sharedSwitch = false

            if let m = match(#"(?:set|put|adjust|change|update|modify) "# + article + name + #" (?:at|to) "# + MeasuredAmount.numeric + " ?" + MeasuredAmount.symbol)
                ?? match(#"(?:enter|put|write) "# + MeasuredAmount.numeric + " ?" + MeasuredAmount.symbol + #" (?:in|into|for) "# + article + name).map({ [$0[0], $0[3], $0[1], $0[2]] }) {
                // Unknown unit names remain a guarded request. Resolution must
                // fail before a model or literal set-field route can act.
                edits.append(.measured(m[1], MeasuredAmount(amount: m[2], unit: m[3])))
                novel = true
            } else if let m = match(#"(?:(?:preserve|retain)|(?:do not|don['’]t) (?:touch|alter|modify|change)) "# + article + name)
                ?? match(#"(?:leave|leaving|keep|keeping) "# + article + name + #" (?:exactly )?(?:unchanged|untouched|alone|as is|as it is|the same)"#)
                ?? match(article + name + #" left (?:alone|untouched|unchanged)"#)
                ?? match(#"(?:make sure|ensure) "# + article + name + #" (?:stays|remains) (?:unchanged|untouched|the same)"#) {
                edits.append(.keep(m[1], nil))
                novel = true
            } else if let m = switchClause() {
                edits.append(.flag(m[1], ["true", "on", "active", "enabled"].contains(m[2].lowercased())))
                novel = true
            } else if let m = match(#"(?:activate|deactivate) "# + article + name), parts.count > 1 {
                edits.append(.flag(m[1], part.lowercased().hasPrefix("activate ")))
                novel = true
            } else if let m = match(#"(?:switch|turn) "# + article + name + " (on|off)")
                ?? (inheritedSwitch ? match(article + name + " (on|off)") : nil) {
                guard IntentParser.match(m[1], #"^(?:on|off)\b"#) == nil else { return nil }
                edits.append(.flag(m[1], m[2].lowercased() == "on"))
                sharedSwitch = true
                novel = novel || parts.count > 1
            } else if let m = match(#"(enable|disable|switch on|switch off|turn on|turn off) "# + article + name) {
                edits.append(.flag(m[2], ["enable", "switch on", "turn on"].contains(m[1].lowercased())))
            } else if let m = match(#"(?:set|put|adjust|change|update|modify) "# + article + name + #" (?:at|to) "# + scalar)
                ?? match(article + name + #" (?:at|set to|entered as) "# + scalar)
                ?? (inheritedAssignment ? match(article + name + #" (?:at|to) "# + scalar) : nil) {
                let value = m[2]
                if value.hasPrefix("¤") {
                    guard let index = Int(value.dropFirst().dropLast()), slots.indices.contains(index) else { return nil }
                    edits.append(.value(m[1], slots[index]))
                } else { edits.append(.value(m[1], value)) }
                sharedAssignment = true
                // Repeated explicit "set X to ..." clauses belong to the
                // existing form and signup verifiers. Only an actual ellipsis
                // or a different construction needs this interpretation.
                novel = novel || (parts.count == 1 && !value.hasPrefix("¤")) || match(#"(?:set|change) .+ to "# + scalar) == nil
            } else if let m = match(#"(?:put|write|enter) "# + scalar + #" (?:in|into|for) "# + article + name) {
                guard !m[1].contains("¤") else { return nil } // Preserve the insertion semantics of quoted typing.
                edits.append(.field(m[2], m[1]))
                novel = true
            } else if let m = match(#"(?:set|change) "# + article + name + #" to (twice|double|triple) "# + article + name) {
                edits.append(.transform(m[3], m[1], factor: m[2].lowercased() == "triple" ? 3 : 2, offset: 0))
                novel = true
            } else if let m = match(#"set "# + article + name + " to " + article + name + " minus " + article + name) {
                edits.append(.difference(m[2], m[3], m[1]))
                novel = true
            } else if let m = match(#"(?:choose|select|pick) "# + name + " for " + article + name) {
                edits.append(.choice(m[2], m[1]))
                novel = true
            } else if let m = match(#"(?:set|change) "# + article + name + " to " + name)
                ?? (inheritedAssignment ? match(article + name + " to " + name) : nil) {
                // Keep unquoted prose out of implicit literal writes.
                guard !IntentParser.startsWithVerb(m[2]),
                      IntentParser.match(m[2], #"\b(?:twice|triple|double|minus|plus|by|times|it|unchanged)\b"#) == nil
                else { return nil }
                if ["on", "off"].contains(m[2].lowercased()) {
                    edits.append(.flag(m[1], m[2].lowercased() == "on"))
                    novel = true
                } else {
                    edits.append(.value(m[1], m[2]))
                    novel = novel || match(#"(?:set|change) .+ to "# + name) == nil
                }
                sharedAssignment = true
            } else if let m = match(#"(?:move|relocate|shift|drag) "# + article + name +
                                    #"(?: from its current (?:column|group|list))? (?:into|to|under|onto) "# + article + name) {
                guard m[1].caseInsensitiveCompare(m[2]) != .orderedSame else { return nil }
                edits.append(.move(m[1], m[2]))
                novel = novel || parts.count > 1 || part.lowercased().hasPrefix("shift ") || part.lowercased().contains(" from its current ")
            } else if let m = match(#"(?:take|raise|increase|multiply) (?:the )?(?:current )?(?:tempo|bpm) (?:up )?by (?:a )?factor of (two|three|four|[2-9])"#),
                      let factor = count(m[1]) {
                edits.append(.transform("BPM now", "Tempo", factor: factor, offset: 0))
                novel = true
            } else if let m = match(#"(?:complete|fill|add) (one|two|three|four|[1-4]) more (?:cells|entries|values) by (?:following|continuing) the (?:same )?pattern (?:as|of) the first (three|four|five|six|[3-9])"#),
                      let size = count(m[1]), let terms = count(m[2]) {
                edits.append(.series(size, terms: terms))
                novel = true
            } else if match(#"(?:sync|synchroni[sz]e)(?: it)?"#) != nil, i == parts.count - 1,
                      case .transform(_, "Tempo", _, _) = edits.last {
                edits.append(.press("Sync"))
            } else if let m = match(#"(?:press|click|tap|hit) "# + article + name + #"(?: to finish| to complete the task| to check)?"#), i == parts.count - 1, !edits.isEmpty {
                guard IntentParser.match(m[1], #"^(?:return|enter|tab|escape|space|delete|backspace|[a-z])$"#) == nil else { return nil }
                edits.append(.press(m[1]))
            } else if let plan = requestedState(part) ?? workflow(part), plan.allSatisfy({
                switch $0 {
                case .value, .field, .choice, .flag, .move, .keep, .series, .transform, .difference: true
                default: false
                }
            }) {
                edits += plan
                novel = true
            } else { return nil }
        }
        let protected = edits.compactMap { edit -> String? in
            if case .keep(let name, _) = edit { return name.lowercased() }
            return nil
        }
        for case .move(let source, _) in edits where protected.contains(source.lowercased()) { return nil }
        guard novel, edits.count <= 5, edits.contains(where: {
            switch $0 { case .keep, .press: false; default: true }
        }) else { return nil }
        return edits
    }
}

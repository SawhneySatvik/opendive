import Foundation

/// Conversation state for a practice reminder and alarm. Only timing slots
/// can be filled by a reply. Earlier exact answers and labels are immutable.
struct SchedulePair: Sendable {
    struct Entry: Sendable, Equatable {
        let kind, label: String
        var time, day: String?
        var approximate: Bool
        var needsTime: Bool { time == nil || approximate }
        var caption: String {
            "\(kind) · \(day ?? "day needed") \(approximate ? "around " : "")\(time ?? "time needed") · \(label)"
        }
    }
    private(set) var entries: [Entry]
    var needsTiming: Bool { entries.contains { $0.needsTime || $0.day == nil } }
    var question: String {
        let days = entries.filter { $0.day == nil }
        if days.count == 2 {
            return entries.map(\.caption).joined(separator: " / ") +
                ". Which day for each? You can say “both tomorrow” or give both days and times in order."
        }
        if let one = days.first { return "Which day for the \(one.kind.lowercased()), today or tomorrow? \(one.label)" }
        if let one = entries.first(where: \.needsTime) {
            return "What exact time for the \(one.kind.lowercased()) \(one.day ?? "")? \(one.label). Use am, pm or 24-hour time."
        }
        return ""
    }

    private static let clock = #"(?:noon|midnight|(?:[a-z]+|[0-9]{1,2})(?::[0-5][0-9])? ?(?:am|pm)|[0-9]{1,2}:[0-5][0-9])"#
    private static func time(_ value: String) -> String? {
        if value.lowercased() == "noon" { return "12:00" }
        if value.lowercased() == "midnight" { return "00:00" }
        if let m = IntentParser.match(value, #"^([0-9]{1,2}):([0-5][0-9])$"#), let h = Int(m[1]), h < 24 {
            return String(format: "%02d:", h) + m[2]
        }
        let words = ["one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve"]
        guard let m = IntentParser.match(value, #"^([a-z]+|[0-9]{1,2})(?::([0-5][0-9]))? ?(am|pm)$"#),
              let h = Int(m[1]) ?? words.firstIndex(of: m[1].lowercased()).map({ $0 + 1 }),
              (1...12).contains(h) else { return nil }
        return String(format: "%02d:%02d", h % 12 + (m[3].lowercased() == "pm" ? 12 : 0), Int(m[2]) ?? 0)
    }

    private static func entry(_ part: String, commonDay: String?) -> Entry? {
        let start = #"^(?:(?:set |create |add )?(?:an? )?(reminder|alarm)|(?:remind me)) "#
        guard let head = IntentParser.match(part, start + "(.+)$") else { return nil }
        let kind = head[1].isEmpty ? "Reminder" : head[1].capitalized
        let timing = #"(?:(today|tomorrow) )?(at|for|around|about|at about) ("# + clock + #")(?: (today|tomorrow))?"#
        let content = head[2]
        let label: String
        let when: [String]?
        if let m = IntentParser.match(content, "^" + timing + " (?:to|called|named|labelled|labeled) (.+)$") {
            when = m
            label = m[5]
        } else if let m = IntentParser.match(content, "^(?:to|called|named|labelled|labeled) (.+?) " + timing + "$") {
            when = Array(m.dropFirst())
            label = m[1]
        } else if let m = IntentParser.match(content, #"^(?:to|called|named|labelled|labeled) (.+)$"#) {
            when = nil
            label = m[1]
        } else { return nil }
        guard IntentParser.match(label, #"^[a-z0-9][a-z0-9 '-]{0,99}$"#) != nil,
              IntentParser.match(label, #"\b(?:then|also|unless|instead|cancel|if|except|or|tomorrow|today|at|around|about|and (?:set|add|create|send|delete|open|click|press|turn|remind|disable|enable))\b"#) == nil
        else { return nil }
        var entry = Entry(kind: kind, label: label, day: commonDay, approximate: false)
        if let when {
            guard when[1].isEmpty || when[4].isEmpty, let hour = time(when[3]) else { return nil }
            let day = (when[1] + when[4]).lowercased()
            if !day.isEmpty {
                guard commonDay == nil || commonDay == day else { return nil }
                entry.day = day
            }
            entry.time = hour
            entry.approximate = when[2].lowercased() != "at" && when[2].lowercased() != "for"
        }
        return entry
    }

    static func attempted(_ text: String) -> Bool {
        let masked = NaturalEditPlan.literalSlots(text)?.0 ?? text
        return IntentParser.match(masked, #"\balarm\b"#) != nil &&
            IntentParser.match(masked, #"\b(?:reminder|remind me)\b"#) != nil
    }

    init?(_ text: String) {
        guard text.utf8.count <= 480, text.rangeOfCharacter(from: .controlCharacters) == nil,
              !SecretHeuristics.containsSecret(text),
              IntentParser.match(text, #"\balarm\b"#) != nil else { return nil }
        var clean = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?i)^(?:please |i want you to |could you |can you )"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[.?]$"#, with: "", options: .regularExpression)
        let prefix = IntentParser.match(clean, #"^(today|tomorrow), (.+)$"#)
        if let prefix { clean = prefix[2] }
        let separator = #"(?i)(?:,? (?:and (?:also |then )?|then |plus )|[.;] |, )(?=(?:(?:set |create |add )?(?:an? )?(?:reminder|alarm)|remind me)\b)"#
        let parts = clean.replacingOccurrences(of: separator, with: "\n", options: .regularExpression).components(separatedBy: "\n")
        guard parts.count == 2 else { return nil }
        let parsed = parts.compactMap { Self.entry($0, commonDay: prefix?[1].lowercased()) }
        guard parsed.count == 2, parsed[0].kind != parsed[1].kind else { return nil }
        entries = parsed
    }

    func clarified(_ reply: String) -> Self? {
        guard needsTiming, reply.utf8.count <= 160, reply.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let text = reply.lowercased().trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?:,? please)?[.!]?$"#, with: "", options: .regularExpression)
        var next = self
        func fill(_ index: Int, day: String, clock: String) -> Bool {
            var current = next.entries[index]
            if !day.isEmpty {
                guard current.day == nil || current.day == day else { return false }
                current.day = day
            }
            if !clock.isEmpty {
                guard let time = Self.time(clock), current.needsTime || current.time == time else { return false }
                current.time = time
                current.approximate = false
            }
            next.entries[index] = current
            return true
        }
        let unresolved = entries.indices.filter { entries[$0].day == nil }
        if let m = IntentParser.match(text, #"^(?:both (?:on |for )?)?(today|tomorrow)(?: for both)?$"#) {
            let both = text.contains("both")
            guard !unresolved.isEmpty, (both ? Array(entries.indices) : unresolved).allSatisfy({
                fill($0, day: m[1], clock: "")
            }) else { return nil }
        } else {
            let parts = text.replacingOccurrences(of: #",? and |, "#, with: "\n", options: .regularExpression)
                .components(separatedBy: "\n")
            guard (1...2).contains(parts.count) else { return nil }
            var used = Set<Int>()
            var named: Bool?
            for (i, part) in parts.enumerated() {
                let pattern = #"^(?:(?:the )?(alarm|reminder) (?:is |for )?)?(?:(today|tomorrow)(?: |$))?(?:(?:at |make it )?("# + Self.clock + "))?$"
                guard let m = IntentParser.match(part, pattern), !m[2].isEmpty || !m[3].isEmpty,
                      named == nil || named == !m[1].isEmpty else { return nil }
                named = !m[1].isEmpty
                let index: Int
                if let n = entries.firstIndex(where: { $0.kind.lowercased() == m[1] }) { index = n }
                else if parts.count == 2 { index = i }
                else if let n = entries.firstIndex(where: \.needsTime),
                        entries.allSatisfy({ $0.day != nil }) || entries.filter(\.needsTime).count == 1 { index = n }
                else { return nil }
                guard used.insert(index).inserted, fill(index, day: m[2], clock: m[3]) else { return nil }
            }
        }
        return next.entries == entries ? nil : next
    }
}

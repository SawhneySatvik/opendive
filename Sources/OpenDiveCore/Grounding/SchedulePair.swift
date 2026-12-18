import Foundation

/// Two independent requests. A fuzzy time or missing day requires an explicit
/// answer for both entries. Only the isolated practice planner has this contract.
struct SchedulePair: Sendable {
    struct Entry: Sendable {
        let kind, label, time: String
        let day: String?
        let approximate: Bool
        var caption: String {
            "\(kind) · \(day ?? "day needed") \(approximate ? "around " : "")\(time) · \(label)"
        }
    }
    let entries: [Entry]
    var needsTiming: Bool { entries.contains { $0.approximate || $0.day == nil } }
    var question: String {
        "Which day and exact time for each? " + entries.map(\.caption).joined(separator: " / ")
            + ". Reply in that order, for example “tomorrow at 10am and tomorrow at 6pm”."
    }

    private static func time(_ value: String) -> String? {
        let words = ["one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve"]
        guard let m = IntentParser.match(value, #"^([a-z]+|[0-9]{1,2})(?::([0-5][0-9]))? ?(am|pm)$"#),
              let h = Int(m[1]) ?? words.firstIndex(of: m[1].lowercased()).map({ $0 + 1 }),
              (1...12).contains(h) else { return nil }
        let hour = h % 12 + (m[3].lowercased() == "pm" ? 12 : 0)
        return String(format: "%02d:%02d", hour, Int(m[2]) ?? 0)
    }

    init?(_ text: String) {
        guard text.utf8.count <= 480, !text.contains("\n"), !SecretHeuristics.containsSecret(text),
              IntentParser.match(text, #"\b(?:reminder|alarm)\b"#) != nil else { return nil }
        let clean = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"(?i)^(?:please |i want you to |could you |can you )"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[.?]$"#, with: "", options: .regularExpression)
        let parts = clean.replacingOccurrences(of: #"(?i),? (?:and (?:also |then )?|then )(?=(?:set |create |add )?(?:an? )?(?:reminder|alarm)\b)"#,
                                              with: "\n", options: .regularExpression).components(separatedBy: "\n")
        guard parts.count == 2 else { return nil }
        var parsed: [Entry] = []
        for part in parts {
            let pattern = #"^(?:set |create |add )?(?:an? )?(reminder|alarm) (?:(today|tomorrow) )?(at|for|around|about) ([a-z0-9:]+ ?(?:am|pm))(?: (today|tomorrow))? to ([a-z0-9][a-z0-9 '-]{0,99})$"#
            guard let m = IntentParser.match(part, pattern), let hour = Self.time(m[4]),
                  m[2].isEmpty || m[5].isEmpty,
                  IntentParser.match(m[6], #"\b(?:then|also|unless|instead|cancel|if|except|or|tomorrow|today|and (?:set|add|create|send|delete|open|click))\b"#) == nil else { return nil }
            let day = (m[2] + m[5]).lowercased()
            parsed.append(Entry(kind: m[1].capitalized, label: m[6], time: hour, day: day.isEmpty ? nil : day,
                                approximate: ["around", "about"].contains(m[3].lowercased())))
        }
        guard parsed[0].kind != parsed[1].kind else { return nil }
        entries = parsed
    }

    private init(entries: [Entry]) { self.entries = entries }

    func clarified(_ reply: String) -> Self? {
        guard needsTiming, reply.utf8.count <= 100,
              let m = IntentParser.match(reply, #"^(today|tomorrow) at ([a-z0-9:]+ ?(?:am|pm)) and (today|tomorrow) at ([a-z0-9:]+ ?(?:am|pm))[.]?$"#) else { return nil }
        var answers: [Entry] = []
        for (i, entry) in entries.enumerated() {
            let day = m[i * 2 + 1].lowercased()
            guard let time = Self.time(m[i * 2 + 2]), entry.approximate || time == entry.time,
                  entry.day == nil || entry.day == day else { return nil }
            answers.append(Entry(kind: entry.kind, label: entry.label, time: time, day: day, approximate: false))
        }
        return Self(entries: answers)
    }
}

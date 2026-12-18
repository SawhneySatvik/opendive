import Foundation

/// A whole user request with an explicit scope per app. Scope changes inside
/// quoted data are never parsed. Each app may appear once, in the stated order.
struct AppPlan: Sendable {
    struct Stage: Sendable {
        let app: String
        let edits: [NaturalEditPlan.Edit]
        var entry: SchedulePair.Entry?
    }
    let stages: [Stage]

    var preview: [String] {
        ["Inspect all requested windows before editing"] + stages.flatMap { stage in
            ["In \(stage.app)"] + (stage.entry.map { [$0.caption] } ?? stage.edits.map(\.preview))
        } + ["Revisit each window to verify the result"]
    }

    private static let separator = #"(?i)(?:,? (?:and then|then|and also|and|plus) |[.;] |, )(?=in [a-z][a-z0-9 -]{0,46}, )"#

    static func attempted(_ text: String) -> Bool {
        // A malformed continuation must not fall back to an executable prefix.
        guard text.utf8.count <= 1024, IntentParser.match(text, #"^(?:please )?in [a-z][a-z0-9 -]{0,46}, "#) != nil else { return false }
        let masked = NaturalEditPlan.literalSlots(text)?.0 ?? text
        return IntentParser.match(masked, #"(?:[.;,] | (?:then|also|and|plus) )in "#) != nil
    }

    init?(_ text: String) {
        guard Self.attempted(text), text.rangeOfCharacter(from: .controlCharacters) == nil,
              let (masked, slots) = NaturalEditPlan.literalSlots(text, keepQuotes: true) else { return nil }
        let pieces = masked.replacingOccurrences(of: Self.separator, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"[.?]$"#, with: "", options: .regularExpression)
            .components(separatedBy: "\n")
        guard (2...3).contains(pieces.count) else { return nil }
        var parsed: [Stage] = []
        for piece in pieces {
            guard let m = IntentParser.match(piece, #"^(?:please )?in ([a-z][a-z0-9-]*(?: [a-z0-9-]+){0,3}), (.+)$"#),
                  !parsed.contains(where: { $0.app.caseInsensitiveCompare(m[1]) == .orderedSame }),
                  !["terminal", "iterm", "keychain access", "passwords"].contains(m[1].lowercased()),
                  IntentParser.match(m[2], #"\b(?:cancel|abort|ignore|never|if|unless|otherwise|or|send|delete|submit|pay|buy)\b"#) == nil
            else { return nil }
            var body = m[2]
            for (i, slot) in slots.enumerated() {
                body = body.replacingOccurrences(of: "¤\(i)¤", with: slot)
            }
            guard let edits = NaturalEditPlan.composed(body, explicitStage: true),
                  edits.allSatisfy({ edit in
                      switch edit {
                      case .flag, .value, .field, .measured, .keep, .choice, .transform, .difference: true
                      default: false
                      }
                  }) else { return nil }
            parsed.append(Stage(app: m[1], edits: edits))
        }
        stages = parsed
    }

    init(schedule: SchedulePair) {
        stages = schedule.entries.map {
            Stage(app: $0.kind == "Reminder" ? "Reminders" : "Clock", edits: [], entry: $0)
        }
    }
}

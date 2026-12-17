import Foundation

/// Narrow, read-only interpretations of labelled AX text. Do not search OCR or
/// the entire desktop for a value that happens to fit a requested operation.
enum VisibleOperands {
    static func read(_ element: UIElementSnapshot) -> (label: String, value: String)? {
        guard element.role == "AXStaticText", element.isEnabled, !element.isSecure,
              element.frame?.isEmpty == false, element.title != nil || element.label != nil,
              element.displayName.utf8.count <= 192 else { return nil }
        let label: String, value: String
        if let m = IntentParser.match(element.displayName, #"^(.+?)\s*[:·=]\s*(.+)$"#) {
            guard element.value == nil || element.value == element.displayName || element.value == m[2] else { return nil }
            label = m[1]
            value = m[2]
        } else {
            guard let v = element.value else { return nil }
            label = element.displayName
            value = v
        }
        guard value.utf8.count <= 160, value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !SecretHeuristics.containsSecret(value) else { return nil }
        return (label, value)
    }

    static func series(_ label: String, _ value: String, count: Int) -> [(String, String)]? {
        guard let m = IntentParser.match(label, #"^([a-z])([1-9][0-9]{0,4}) to ([a-z])([1-9][0-9]{0,4})$"#),
              m[1].lowercased() == m[3].lowercased(), let first = Int(m[2]), let last = Int(m[4]),
              (3...12).contains(last - first + 1), (1...4).contains(count) else { return nil }
        let parts = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let values = parts.compactMap { IntentParser.match($0, #"^-?[0-9]{1,9}$"#) == nil ? nil : Int($0) }
        guard parts.count == last - first + 1, values.count == parts.count, let end = values.last else { return nil }
        let step = values[1] - values[0]
        guard zip(values, values.dropFirst()).allSatisfy({ $1 - $0 == step }) else { return nil }
        return (1...count).map { (m[1] + String(last + $0), String(end + step * $0)) }
    }

    /// Without a year, comparing across months can silently cross New Year.
    static func earliestLoan(_ source: String) -> String? {
        var month: String?
        var loans: [String: Int] = [:]
        for entry in source.components(separatedBy: ",") {
            guard let m = IntentParser.match(entry, #"^ *([a-z][a-z-]{0,24}) ([0-9]{1,2}) ([a-z]{3})$"#),
                  let day = Int(m[2]), let limit = NaturalEditPlan.monthDays[m[3].lowercased()],
                  (1...limit).contains(day), month == nil || m[3].lowercased() == month,
                  loans[m[1].lowercased()] == nil else { return nil }
            month = m[3].lowercased()
            loans[m[1].lowercased()] = day
        }
        guard loans.count >= 2, let first = loans.values.min() else { return nil }
        let names = loans.filter { $0.value == first }.keys
        return names.count == 1 ? names.first : nil
    }
}

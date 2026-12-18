import Foundation

/// Resolve only complete control names. Removing a role word is a last resort,
/// never a way to bypass an exact, inaccessible or ambiguous control.
struct ControlBinding: Sendable {
    let name: String
    var measured = false

    private static func key(_ label: String) -> String {
        let lower = label.lowercased()
        guard IntentParser.match(lower, #"^[a-z][a-z0-9]*(?:[ _-]+[a-z0-9]+)*$"#) != nil else { return lower }
        let packed = lower.filter { !" _-".contains($0) }
        // Only whole-label equivalents. Never strip a modifier or negate a toggle.
        switch packed {
        case "colour", "color": return "color"
        case "colourtheme", "colortheme": return "colortheme"
        case "opacity", "alpha": return "opacity"
        case "autosave", "automaticsave": return "autosave"
        case "fullscreen", "fullscreenmode": return "fullscreen"
        case "wordwrap", "wraptext": return "wordwrap"
        case "showgrid", "displaygrid": return "showgrid"
        default: return packed
        }
    }

    func resolve(in state: DesktopState) -> UIElementSnapshot? {
        let all = state.elements.filter { $0.pid == state.frontmostApp?.pid && $0.window == 0 }
        func base(_ element: UIElementSnapshot) -> String {
            let label = element.displayName
            return measured ? MeasuredAmount.splitLabel(label).0 : label
        }
        let exact = all.filter { $0.displayName.caseInsensitiveCompare(name) == .orderedSame }
        var found = exact
        var role = ""
        if found.isEmpty {
            let key = Self.key(name)
            found = all.filter { Self.key(base($0)) == key }
            if found.isEmpty, let m = IntentParser.match(name, #"^(.+) (field|value|button|switch|toggle|checkbox|setting|parameter)$"#) {
                let shortened = Self.key(m[1])
                found = all.filter { Self.key(base($0)) == shortened }
                role = m[2].lowercased()
            }
        }
        guard found.count == 1, let e = found.first, !e.isSecure, e.isEnabled,
              e.frame?.isEmpty == false, e.title != nil || e.label != nil else { return nil }
        switch role {
        case "": return e
        case "button": return e.role == "AXButton" ? e : nil
        case "switch", "toggle", "checkbox": return ["AXSwitch", "AXCheckBox"].contains(e.role) ? e : nil
        case "setting": return ["AXSwitch", "AXCheckBox", "AXPopUpButton", "AXTextField"].contains(e.role) ? e : nil
        default: return e.isEditableText ? e : nil
        }
    }
}

/// Quantities need a unit on the field or its current value. All conversions
/// use bounded base-10 arithmetic and must round-trip without rounding.
struct MeasuredAmount: Sendable {
    private struct Unit: Sendable, Equatable {
        let dimension: String
        let factor: Int
    }
    private static let units: [String: Unit] = {
        var table: [String: Unit] = [:]
        func add(_ dimension: String, _ factor: Int, _ names: String) {
            for name in names.split(separator: " ") { table[String(name)] = Unit(dimension: dimension, factor: factor) }
        }
        add("time", 1, "ms millisecond milliseconds")
        add("time", 1000, "s sec secs second seconds")
        add("time", 60000, "min mins minute minutes")
        add("time", 3600000, "h hr hrs hour hours")
        add("time", 86400000, "day days")
        add("length", 1, "mm millimeter millimeters millimetre millimetres")
        add("length", 10, "cm centimeter centimeters centimetre centimetres")
        add("length", 1000, "m meter meters metre metres")
        add("volume", 1, "ml milliliter milliliters millilitre millilitres")
        add("volume", 1000, "l liter liters litre litres")
        add("percent", 1, "% percent")
        add("speed", 1, "rpm")
        add("pressure", 1, "psi")
        add("angle", 1, "° degree degrees")
        add("characters", 1, "char chars character characters")
        add("pixels", 1, "px pixel pixels")
        return table
    }()
    static let numeric = #"(-?[0-9]{1,9}(?:\.[0-9]{1,4})?)"#
    static let symbol = #"([a-z]+|%|°)"#
    let amount, unit: String

    static func splitLabel(_ label: String) -> (String, String?) {
        guard let m = IntentParser.match(label, #"^(.+?) (?:\(([a-z%°]+)\)|\[([a-z%°]+)\])$"#)
        else { return (label, nil) }
        return (m[1], m[2].isEmpty ? m[3] : m[2])
    }

    private static func decimal(_ raw: String) -> Decimal? {
        guard IntentParser.match(raw, "^" + numeric + "$") != nil else { return nil }
        return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func parse(_ value: String) -> (number: Decimal?, unit: String?)? {
        if value.isEmpty { return (nil, nil) }
        guard let m = IntentParser.match(value, "^" + numeric + "(?: ?" + symbol + ")?$"),
              let n = decimal(m[1]) else { return nil }
        return (n, m[2].isEmpty ? nil : m[2])
    }

    private func target(_ element: UIElementSnapshot) -> (Decimal, String?)? {
        guard let current = element.value, let parsed = Self.parse(current),
              let from = Self.units[unit.lowercased()], let requested = Self.decimal(amount) else { return nil }
        let labelUnit = Self.splitLabel(element.displayName).1
        guard let symbol = labelUnit ?? parsed.unit, let to = Self.units[symbol.lowercased()],
              to.dimension == from.dimension,
              parsed.unit.map({ Self.units[$0.lowercased()] == to }) ?? true else { return nil }
        let scaled = requested * Decimal(from.factor)
        let answer = scaled / Decimal(to.factor)
        guard answer * Decimal(to.factor) == scaled, Self.decimal("\(answer)") == answer else { return nil }
        return (answer, parsed.unit)
    }

    func render(in element: UIElementSnapshot) -> String? {
        guard let (number, suffix) = target(element) else { return nil }
        return "\(number)" + (suffix.map { " " + $0 } ?? "")
    }

    func matches(_ element: UIElementSnapshot, original: UIElementSnapshot) -> Bool {
        guard let (expected, _) = target(original), let (now, _) = target(element),
              let value = element.value, let actual = Self.parse(value) else { return false }
        // A changed display unit is a change in scope even for a zero value.
        let old = Self.splitLabel(original.displayName).1 ?? Self.parse(original.value ?? "")?.unit
        let fresh = Self.splitLabel(element.displayName).1 ?? actual.unit
        guard let old, let fresh, Self.units[old.lowercased()] == Self.units[fresh.lowercased()] else { return false }
        return expected == now && actual.number == expected
    }
}

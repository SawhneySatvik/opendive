import Foundation

public struct ElementMatch: Sendable, Hashable {
    public var element: UIElementSnapshot
    public var score: Double
    /// Score margin over the runner-up; small margins mean the target is ambiguous.
    public var margin: Double
    public var reason: String
}

/// Deterministic, local grounding of a natural-language target phrase to an accessibility element.
/// Typical latency is tens of microseconds per hundred elements — orders of magnitude below any
/// model-based grounding — which is why the semantic-first architectures route here first.
public enum ElementMatcher {
    public static let roleHints: [String: [String]] = [
        "button": ["AXButton", "AXMenuButton", "AXPopUpButton", "AXToolbarButton"],
        "link": ["AXLink"],
        "checkbox": ["AXCheckBox"], "check box": ["AXCheckBox"], "toggle": ["AXCheckBox", "AXSwitch"], "switch": ["AXSwitch", "AXCheckBox"],
        "field": ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"], "text field": ["AXTextField"],
        "box": ["AXTextField", "AXTextArea", "AXCheckBox", "AXComboBox"], "input": ["AXTextField", "AXTextArea"],
        "search": ["AXSearchField", "AXTextField"],
        "tab": ["AXTab", "AXTabButton", "AXRadioButton"], "menu": ["AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton"],
        "menu item": ["AXMenuItem"], "popup": ["AXPopUpButton"], "dropdown": ["AXPopUpButton", "AXComboBox"],
        "option": ["AXRadioButton", "AXMenuItem", "AXRow"], "radio": ["AXRadioButton"], "row": ["AXRow", "AXCell"],
        "cell": ["AXCell", "AXTextField"], "item": ["AXRow", "AXMenuItem", "AXCell", "AXStaticText"],
        "slider": ["AXSlider"], "area": ["AXTextArea"], "editor": ["AXTextArea"], "document": ["AXTextArea"],
        "folder": ["AXGroup", "AXRow", "AXCell", "AXOutline"], "file": ["AXRow", "AXCell", "AXImage"],
        "section": ["AXGroup"], "pane": ["AXGroup"], "panel": ["AXGroup"], "list": ["AXList", "AXOutline", "AXTable"],
        "mode": ["AXRadioButton", "AXCheckBox", "AXSwitch", "AXPopUpButton", "AXMenuItem"],
        "setting": ["AXCheckBox", "AXSwitch", "AXRadioButton", "AXPopUpButton", "AXSlider"],
    ]

    static let fillerWords: Set<String> = ["the", "a", "an", "on", "in", "into", "to", "of", "my", "this", "that", "please", "for"]

    public static func normalize(_ s: String) -> String {
        // ASCII fast path (the common case for UI labels): lowercase, keep [a-z0-9], collapse the rest to single spaces.
        var out: [UInt8] = []
        out.reserveCapacity(s.utf8.count)
        var ascii = true, pendingSpace = false
        for b in s.utf8 {
            if b >= 0x80 { ascii = false; break }
            let c = (b >= 65 && b <= 90) ? b + 32 : b
            if (c >= 97 && c <= 122) || (c >= 48 && c <= 57) {
                if pendingSpace && !out.isEmpty { out.append(32) }
                pendingSpace = false
                out.append(c)
            } else if c != 46 {  // dots are dropped ("Save…" / "Save...")
                pendingSpace = true
            }
        }
        if ascii { return String(decoding: out, as: UTF8.self) }
        let lowered = s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        let cleaned = lowered.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(cleaned).split(separator: " ").joined(separator: " ")
    }

    static func tokens(_ s: String) -> [String] { tokens(normalized: normalize(s)) }
    static func tokens(normalized n: String) -> [String] {
        n.split(separator: " ").map(String.init).filter { !fillerWords.contains($0) }
    }

    /// Normalized Levenshtein similarity in [0, 1].
    public static func similarity(_ a: String, _ b: String) -> Double {
        // UTF-16 code units: inputs are already normalized, and grapheme iteration is ~10× slower.
        let x = Array(a.utf16), y = Array(b.utf16)
        // Length difference bounds the distance from below; skip hopeless pairs cheaply.
        if x.isEmpty || y.isEmpty { return x.isEmpty && y.isEmpty ? 1 : 0 }
        if Double(abs(x.count - y.count)) / Double(max(x.count, y.count)) > 0.6 { return 1 - Double(abs(x.count - y.count)) / Double(max(x.count, y.count)) }
        if x.isEmpty || y.isEmpty { return x.isEmpty && y.isEmpty ? 1 : 0 }
        var prev = Array(0...y.count), cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Extracts a trailing role hint ("the Save button" → ("save", ["AXButton", …])).
    public static func splitRoleHint(_ phrase: String) -> (name: String, roles: [String]?) {
        let n = normalize(phrase)
        let hints = roleHints.keys.sorted(by: { $0.count > $1.count })
        // Trailing hints win ("the Search field" → "search" + field roles), then leading ones.
        for hint in hints where n.hasSuffix(" " + hint) {
            let rest = String(n.dropLast(hint.count + 1))
            if !rest.isEmpty { return (rest, roleHints[hint]) }
        }
        for hint in hints where n.hasPrefix(hint + " ") {
            let rest = String(n.dropFirst(hint.count + 1))
            if !rest.isEmpty && roleHints[rest] == nil { return (rest, roleHints[hint]) }
        }
        return (n, nil)
    }

    public static func score(_ e: UIElementSnapshot, phrase: String, roles: [String]?) -> (Double, String) {
        score(e, target: normalize(phrase), targetTokens: Set(tokens(phrase)), roles: roles)
    }

    static func score(_ e: UIElementSnapshot, target: String, targetTokens tt: Set<String>, roles: [String]?) -> (Double, String) {
        guard !target.isEmpty else { return (0, "empty") }
        var candidates = [e.title, e.label, e.placeholder, e.identifier, e.help].compactMap { $0 }.map(normalize).filter { !$0.isEmpty }
        if e.role == "AXStaticText" || e.role == "AXCell" || e.role == "AXRow", let v = e.value { candidates.append(normalize(v)) }
        guard !candidates.isEmpty else { return (0, "unnamed") }
        var best = 0.0, why = ""
        for c in candidates {
            var s: Double
            var r: String
            if c == target { s = 1.0; r = "exact" }
            else if c.hasPrefix(target) || target.hasPrefix(c) && c.count >= 3 {
                s = 0.88 * Double(min(c.count, target.count)) / Double(max(c.count, target.count)) + 0.1; r = "prefix"
            } else {
                let ct = Set(tokens(normalized: c))
                let jacc = ct.isEmpty ? 0 : Double(ct.intersection(tt).count) / Double(ct.union(tt).count)
                // Edit distance is the expensive part: compute it only when it could change the result.
                let lenBound = 1 - Double(abs(c.utf16.count - target.utf16.count)) / Double(max(c.utf16.count, target.utf16.count))
                let lev = lenBound * 0.8 > max(best, jacc * 0.85) ? similarity(c, target) : 0
                s = max(jacc * 0.85, lev * 0.8)
                r = jacc * 0.85 >= lev * 0.8 ? "tokens" : "fuzzy"
                if c.contains(target) && target.count >= 3 { s = max(s, 0.72); r = "contains" }
            }
            if s > best { best = s; why = r }
        }
        if let roles {
            if roles.contains(e.role) { best = min(1, best + 0.08); why += "+role" } else { best *= 0.7; why += "-role" }
        }
        if !e.isEnabled { best *= 0.6; why += "-disabled" }
        if e.frame == nil || e.frame!.width < 1 || e.frame!.height < 1 { best *= 0.85; why += "-noframe" }
        if !e.isActionable && e.role != "AXStaticText" { best *= 0.9 }
        return (best, why)
    }

    /// Returns the best match, or nil if no element scores above `threshold`.
    public static func bestMatch(for phrase: String, in elements: [UIElementSnapshot], roles explicitRoles: [String]? = nil,
                                 threshold: Double = 0.55, preferActionable: Bool = true) -> ElementMatch? {
        let (name, hinted) = splitRoleHint(phrase)
        let roles = explicitRoles ?? hinted
        var scored: [(UIElementSnapshot, Double, String)] = []
        let p = name.isEmpty ? phrase : name
        let target = normalize(p), tt = Set(tokens(p))
        for e in elements where !e.isSecure {
            var (s, why) = score(e, target: target, targetTokens: tt, roles: roles)
            if preferActionable && e.isActionable { s = min(1, s + 0.03) }
            if s > 0 { scored.append((e, s, why)) }
        }
        scored.sort { $0.1 > $1.1 }
        guard let top = scored.first, top.1 >= threshold else { return nil }
        // Elements sharing the same name & role (e.g. label text + its button) shouldn't count as ambiguity.
        let runnerUp = scored.dropFirst().first { $0.0.displayName != top.0.displayName || $0.0.role != top.0.role }
        return ElementMatch(element: top.0, score: top.1, margin: top.1 - (runnerUp?.1 ?? 0), reason: top.2)
    }
}

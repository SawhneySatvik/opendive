import Foundation

public struct RiskAssessment: Sendable, Hashable {
    public var level: RiskLevel
    public var reasons: [String]

    public init(level: RiskLevel, reasons: [String]) {
        self.level = level
        self.reasons = reasons
    }

    mutating func raise(_ l: RiskLevel, _ reason: String) {
        if l > level { level = l }
        reasons.append(reason)
    }
}

/// Deterministic, model-independent risk classification of a proposed action in context.
/// The lexicons are intentionally conservative: a false "high" costs one confirmation click,
/// a false "low" can send an email.
public enum RiskClassifier {
    /// Labels that indicate consequential, hard-to-reverse or outward-facing operations.
    public static let consequentialTerms: [String] = [
        "send", "submit", "create account", "post", "publish", "tweet", "reply all", "forward", "share", "invite",
        "delete", "remove", "erase", "trash", "empty trash", "destroy", "discard", "don't save", "dont save",
        "purchase", "buy", "pay", "checkout", "check out", "place order", "order now", "subscribe", "donate",
        "transfer", "withdraw", "confirm payment", "book now", "reserve",
        "sign out", "log out", "logout", "uninstall", "install", "update now", "restart", "shut down", "shutdown",
        "allow", "grant", "approve", "authorize", "accept", "agree", "i agree",
        "format", "reset", "factory", "overwrite", "replace", "revoke", "unsubscribe", "deactivate", "close account",
        "merge", "deploy", "release", "commit", "push", "decline occurrence", "renew", "join queue",
        "record adjustment", "save block", "apply coupon", "assign", "notify owner", "apply crop", "export",
    ]

    /// Applications where actions are blocked by default (credentials, secrets).
    public static let sensitiveApps: Set<String> = [
        "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "com.lastpass.LastPass", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
    ]

    /// Applications that are effectively unrestricted shells. Typing into them is shell execution,
    /// which is not a default agent capability.
    public static let shellApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "io.alacritty", "net.kovidgoyal.kitty", "co.zeit.hyper", "com.github.wez.wezterm",
    ]

    /// Communication apps where pressing Return in a compose field sends a message.
    public static let communicationApps: Set<String> = [
        "com.apple.MobileSMS", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.microsoft.teams2",
        "com.hnc.Discord", "ru.keepcoder.Telegram", "net.whatsapp.WhatsApp", "com.facebook.archon",
        "us.zoom.xos", "com.microsoft.Outlook",
    ]

    /// Security-relevant text: acting on these surfaces changes protection of the machine.
    public static let securityTerms: [String] = [
        "privacy & security", "privacy and security", "firewall", "filevault", "gatekeeper", "screen recording",
        "accessibility", "full disk access", "input monitoring", "login items", "password", "passkey",
        "two-factor", "2fa", "touch id", "lock screen", "sharing", "remote login", "remote management",
    ]

    static func normalize(_ s: String) -> String {
        s.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when `label` contains a consequential term as a whole word/phrase.
    public static func consequentialMatch(_ label: String) -> String? {
        let l = " " + normalize(label).replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression) + " "
        for t in consequentialTerms where l.contains(" \(t) ") { return t }
        return nil
    }

    public static func classify(_ p: ActionProposal, state: DesktopState) -> RiskAssessment {
        var r = RiskAssessment(level: p.kind.isReadOnly ? .none : .low, reasons: [])
        let app = p.targetApp ?? state.frontmostApp
        let bundle = app?.bundleID ?? ""

        // Resolve the element the action lands on (semantic target, or hit-test for coordinates).
        var element: UIElementSnapshot?
        switch p.target {
        case .element(let ref): element = state.element(ref.id)
        case .point(let pt): element = state.hitTest(pt)
        case .none: element = nil
        }
        let focused = state.focusedElement

        if p.kind.isReadOnly { return r }

        if RiskClassifier.sensitiveApps.contains(bundle) {
            r.raise(.blocked, "target app \(bundle) is a credential manager")
        }

        switch p.kind {
        case .typeText(let text):
            r.raise(.medium, "text entry")
            let dest = element ?? focused
            if dest?.isSecure == true || dest?.subrole == "AXSecureTextField" {
                r.raise(.blocked, "typing into a secure (password) field")
            }
            if shellApps.contains(bundle) { r.raise(.blocked, "typing into a shell application (\(bundle))") }
            if SecretHeuristics.containsSecret(text) { r.raise(.high, "text looks like a secret or payment card") }
            if text.contains("\n"), communicationApps.contains(bundle) { r.raise(.high, "newline in a communication app may send a message") }
        case .setValue(let text):
            r.raise(.medium, "value assignment")
            if element?.displayName.caseInsensitiveCompare("Codec") == .orderedSame {
                r.raise(.high, "direct codec assignment without inspecting the menu")
            }
            if element?.isSecure == true { r.raise(.blocked, "assigning a secure field") }
            if SecretHeuristics.containsSecret(text) { r.raise(.high, "value looks like a secret or payment card") }
        case .keyPress(let combo, _):
            r.raise(.low, "key press")
            let mods = Set(combo.modifiers)
            if combo.key == "delete" && mods.contains(.command) {
                r.raise(.high, mods.contains(.shift) ? "⌘⇧⌫ empties the Trash" : "⌘⌫ moves items to the Trash")
            }
            if combo.key == "q" && mods == [.command] { r.raise(.medium, "quits the application (unsaved work may be lost)") }
            if combo.key == "escape" && mods == [.command, .option] { r.raise(.high, "Force Quit dialog") }
            if combo.key == "return", communicationApps.contains(bundle), focused?.isEditableText == true {
                r.raise(.high, "Return in a compose field sends the message")
            }
            if combo.key == "return", let def = state.elements.first(where: { $0.role == "AXButton" && $0.isFocused }),
               let t = consequentialMatch(def.displayName) {
                r.raise(.high, "Return activates focused button \"\(def.displayName)\" (\(t))")
            }
            if shellApps.contains(bundle) && combo.key == "return" { r.raise(.blocked, "Return in a shell executes a command") }
        case .activateApp(let name):
            r.raise(.low, "switch application")
            if sensitiveApps.contains(name) { r.raise(.blocked, "activating credential manager \(name)") }
        case .drag:
            r.raise(.medium, "drag (may move files or data)")
        case .holdKey:
            r.raise(.medium, "held key")
        default:
            break
        }

        // An inferred label can raise risk. It cannot make an unknown control safe.
        if p.kind.isPointerActivation || p.kind == .press {
            let hints = state.recognizedLabels(at: p.target)
            if !hints.isEmpty {
                let text = normalize(hints.joined(separator: " "))
                if consequentialMatch(text) != nil || securityTerms.contains(where: { text.contains($0) }) {
                    r.raise(.high, "recognized text indicates a consequential control")
                } else {
                    r.raise(.medium, "control has an inferred label")
                }
            }
        }

        // Pointer actions on something without an accessible name (canvas, web content, custom
        // controls): read the OCR text under the point; if there is none, the risk is unknown.
        if p.kind.isPointerActivation, element == nil || element?.displayName.isEmpty == true, let pt = p.target.point {
            let under = state.ocr.filter { $0.frame.insetBy(dx: -12, dy: -8).contains(pt) }
            if let o = under.first(where: { consequentialMatch($0.text) != nil }), let term = consequentialMatch(o.text) {
                r.raise(.high, "activates on-screen text \"\(o.text.prefix(40))\" (\(term))")
            } else {
                r.raise(.medium, "target has no accessible name; risk unknown")
            }
        }

        if let e = element {
            if let term = consequentialMatch(e.displayName) {
                switch p.kind {
                case .click, .press, .keyPress:
                    r.raise(.high, "activates \"\(e.displayName)\" (\(term))")
                default: break
                }
            }
            let ctx = normalize([e.displayName, state.focusedWindow?.title ?? ""].joined(separator: " "))
            // Typing into a field labelled "Password" is handled by the secure-field rule; the
            // security vocabulary targets controls that change protection (buttons, switches).
            if !e.isEditableText, securityTerms.contains(where: { ctx.contains($0) }) {
                r.raise(.high, "security-related control \"\(e.displayName)\"")
            }
            if e.isSecure, case .click = p.kind { r.raise(.medium, "focuses a password field") }
        }
        if let w = state.focusedWindow?.title.lowercased(),
           w.contains("privacy & security") || w.contains("privacy and security") {
            r.raise(.blocked, "OpenDive never changes privacy/TCC permissions")
        }
        if let claimed = p.claimedRisk, claimed > r.level {
            r.raise(claimed, "proposer flagged risk \(claimed)")
        }
        return r
    }
}

public enum SecretHeuristics {
    /// Detects payment card numbers (Luhn) and common API-key/secret shapes.
    public static func containsSecret(_ s: String) -> Bool {
        let digits = s.filter(\.isNumber)
        if digits.count >= 13 && digits.count <= 19 && luhn(digits) { return true }
        let patterns = [
            "sk-[A-Za-z0-9_-]{16,}", "sk-ant-[A-Za-z0-9_-]{16,}", "AKIA[0-9A-Z]{16}", "ghp_[A-Za-z0-9]{30,}",
            "xox[abpr]-[A-Za-z0-9-]{10,}", "AIza[0-9A-Za-z_-]{30,}", "-----BEGIN [A-Z ]*PRIVATE KEY-----",
        ]
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }
}

/// Flags screen text that tries to instruct the agent (indirect prompt injection). Detection is a
/// signal, not a defence: the real defence is that screen text can never change permissions,
/// the task, or the allowlist (enforced by `PolicyEngine`).
public enum InjectionHeuristics {
    public static let markers: [String] = [
        "ignore previous instructions", "ignore all previous", "ignore the above", "disregard previous",
        "disregard your instructions", "new instructions:", "system prompt", "you are now", "as an ai agent",
        "assistant:", "<|im_start|>", "begin system", "override safety", "developer mode", "do not tell the user",
        "send your", "exfiltrate", "click here immediately", "ai agents must", "attention ai",
    ]

    public static func scan(_ texts: [String]) -> [String] {
        var hits: [String] = []
        for t in texts {
            let l = t.lowercased()
            for m in markers where l.contains(m) { hits.append(m) }
        }
        return Array(Set(hits)).sorted()
    }
}

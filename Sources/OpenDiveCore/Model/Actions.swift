import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public enum MouseButton: String, Codable, Sendable, Hashable { case left, right, middle }

public enum KeyModifier: String, Codable, Sendable, Hashable, CaseIterable, Comparable {
    case command, control, option, shift, function

    public static func < (a: KeyModifier, b: KeyModifier) -> Bool { a.rawValue < b.rawValue }

    /// Parses provider spellings: `cmd`, `super`, `meta`, `ctrl`, `alt`, `opt`, `fn`, …
    public static func parse(_ token: String) -> KeyModifier? {
        switch token.lowercased() {
        case "cmd", "command", "super", "meta", "win", "windows", "⌘": return .command
        case "ctrl", "control", "ctl", "⌃": return .control
        case "alt", "option", "opt", "⌥": return .option
        case "shift", "⇧": return .shift
        case "fn", "function": return .function
        default: return nil
        }
    }
}

/// A normalized keyboard chord: one non-modifier key plus modifiers.
public struct KeyCombo: Codable, Sendable, Hashable, CustomStringConvertible {
    /// Normalized key name: single characters lowercased (`s`, `1`, `/`) or named keys
    /// (`return`, `tab`, `escape`, `space`, `delete`, `forwarddelete`, `left`, `right`, `up`, `down`,
    /// `home`, `end`, `pageup`, `pagedown`, `f1`…`f20`).
    public var key: String
    public var modifiers: [KeyModifier]

    public init(key: String, modifiers: [KeyModifier] = []) {
        self.key = key
        self.modifiers = Array(Set(modifiers)).sorted()
    }

    public var description: String {
        (modifiers.map(\.rawValue) + [key]).joined(separator: "+")
    }

    static let keyAliases: [String: String] = [
        "enter": "return", "ret": "return", "kp_enter": "return", "newline": "return",
        "esc": "escape", "backspace": "delete", "back_space": "delete", "del": "forwarddelete",
        "forward_delete": "forwarddelete", "arrowleft": "left", "arrowright": "right", "arrowup": "up",
        "arrowdown": "down", "page_up": "pageup", "page_down": "pagedown", "prior": "pageup", "next": "pagedown",
        "spacebar": "space", " ": "space", "minus": "-", "equal": "=", "plus": "=", "comma": ",", "period": ".",
        "slash": "/", "backslash": "\\", "semicolon": ";", "apostrophe": "'", "grave": "`",
        "bracketleft": "[", "bracketright": "]", "iso_left_tab": "tab",
    ]

    public static let namedKeys: Set<String> = Set([
        "return", "tab", "escape", "space", "delete", "forwarddelete", "left", "right", "up", "down",
        "home", "end", "pageup", "pagedown", "capslock", "help",
    ]).union((1...20).map { "f\($0)" })

    /// Parses chords such as `cmd+s`, `ctrl+shift+Tab`, `Return`, `alt+F4`, `super+space`.
    public static func parse(_ text: String) -> KeyCombo? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        // A lone "+" is the plus key.
        let parts: [String]
        if trimmed == "+" { parts = ["+"] } else {
            parts = trimmed.split(separator: "+", omittingEmptySubsequences: true).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
        }
        var mods: [KeyModifier] = []
        var key: String?
        for (i, p) in parts.enumerated() {
            if i < parts.count - 1, let m = KeyModifier.parse(p) { mods.append(m); continue }
            if i == parts.count - 1 {
                if let m = KeyModifier.parse(p), parts.count == 1 {
                    // A bare modifier press (rare): represent as the modifier name.
                    return KeyCombo(key: m.rawValue, modifiers: [])
                }
                key = normalizeKey(p)
            } else {
                return nil
            }
        }
        guard let k = key, !k.isEmpty else { return nil }
        return KeyCombo(key: k, modifiers: mods)
    }

    public static func normalizeKey(_ raw: String) -> String {
        let lower = raw.lowercased()
        if let alias = keyAliases[lower] { return alias }
        return lower
    }

    public var isValid: Bool {
        key.count == 1 || Self.namedKeys.contains(key) || KeyModifier(rawValue: key) != nil
    }
}

public struct ElementRef: Codable, Sendable, Hashable {
    public var id: ElementID
    public var role: String
    public var name: String
    public var frame: CGRect?

    public init(id: ElementID, role: String, name: String, frame: CGRect?) {
        self.id = id
        self.role = role
        self.name = name
        self.frame = frame
    }

    public init(_ e: UIElementSnapshot) {
        self.init(id: e.id, role: e.role, name: e.displayName, frame: e.frame)
    }
}

public enum ActionTarget: Codable, Sendable, Hashable {
    case element(ElementRef)
    /// Global screen point (top-left origin, points).
    case point(CGPoint)
    case none

    public var point: CGPoint? {
        switch self {
        case .element(let e): return e.frame.map { CGPoint(x: $0.midX, y: $0.midY) }
        case .point(let p): return p
        case .none: return nil
        }
    }
}

public struct Annotation: Codable, Sendable, Hashable {
    public enum Shape: String, Codable, Sendable, Hashable { case highlight, circle, arrow, label }
    public var shape: Shape
    public var rect: CGRect
    public var text: String?

    public init(shape: Shape, rect: CGRect, text: String? = nil) {
        self.shape = shape
        self.rect = rect
        self.text = text
    }
}

/// Every operation the system can perform. There is intentionally no shell, file-system or
/// network action: the agent can only act through the user interface.
public enum ActionKind: Codable, Sendable, Hashable {
    case click(button: MouseButton, count: Int, modifiers: [KeyModifier])
    case moveMouse
    case drag(to: CGPoint, modifiers: [KeyModifier])
    case mouseDown
    case mouseUp
    /// Wheel clicks; positive `dy` scrolls content down (toward the end), positive `dx` right.
    case scroll(dx: Int, dy: Int, modifiers: [KeyModifier])
    case typeText(String)
    case keyPress(KeyCombo, repeatCount: Int)
    case holdKey(KeyCombo, seconds: Double)
    /// Accessibility press (`AXPress`) on an element.
    case press
    /// Accessibility value assignment (`AXValue`) on an editable element.
    case setValue(String)
    case focus
    case activateApp(String)
    case wait(seconds: Double)
    case observe
    case zoom(CGRect)
    case annotate(Annotation)
    case clearAnnotations

    public var name: String {
        switch self {
        case .click(let b, let n, _): return n >= 2 ? (n == 2 ? "double_click" : "triple_click") : "\(b.rawValue)_click"
        case .moveMouse: return "move_mouse"
        case .drag: return "drag"
        case .mouseDown: return "mouse_down"
        case .mouseUp: return "mouse_up"
        case .scroll: return "scroll"
        case .typeText: return "type"
        case .keyPress: return "key"
        case .holdKey: return "hold_key"
        case .press: return "press"
        case .setValue: return "set_value"
        case .focus: return "focus"
        case .activateApp: return "activate_app"
        case .wait: return "wait"
        case .observe: return "observe"
        case .zoom: return "zoom"
        case .annotate: return "annotate"
        case .clearAnnotations: return "clear_annotations"
        }
    }

    /// Pointer actions that activate whatever is under them.
    public var isPointerActivation: Bool {
        switch self {
        case .click, .mouseDown, .mouseUp: return true
        default: return false
        }
    }

    /// Actions that are never meaningfully repeated back-to-back (scrolls and key presses can be).
    public var isNonRepeatable: Bool {
        switch self {
        case .click, .press, .setValue, .typeText, .drag, .activateApp, .focus: return true
        default: return false
        }
    }

    /// Actions that cannot change application state.
    public var isReadOnly: Bool {
        switch self {
        case .observe, .zoom, .wait, .annotate, .clearAnnotations: return true
        default: return false
        }
    }

    /// Actions that only affect the OpenDive overlay (allowed in Assist mode).
    public var isOverlayOnly: Bool {
        switch self {
        case .annotate, .clearAnnotations: return true
        default: return false
        }
    }

    /// Whether the action synthesizes physical input (as opposed to semantic AX actions).
    public var isPhysicalInput: Bool {
        switch self {
        case .click, .moveMouse, .drag, .mouseDown, .mouseUp, .scroll, .typeText, .keyPress, .holdKey: return true
        default: return false
        }
    }
}

public enum RiskLevel: Int, Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    case none = 0, low, medium, high, blocked

    public static func < (a: RiskLevel, b: RiskLevel) -> Bool { a.rawValue < b.rawValue }

    public var description: String {
        switch self {
        case .none: return "none"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .blocked: return "blocked"
        }
    }
}

public enum ProposalSource: Codable, Sendable, Hashable {
    case model(provider: String, model: String)
    case deterministic(rule: String)
    case user
}

/// A typed, fully attributed action proposal. Proposals are *requests*: nothing is executed
/// until the local policy engine authorizes it against the current desktop state and
/// cancellation generation.
public struct ActionProposal: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var sessionID: UUID
    public var taskID: UUID
    /// Cancellation generation at the time the proposal was produced.
    public var generation: UInt64
    /// Desktop observation version the proposal was derived from.
    public var observationVersion: UInt64
    public var kind: ActionKind
    public var target: ActionTarget
    public var targetApp: AppIdentity?
    public var preconditions: [Condition]
    public var postconditions: [Condition]
    /// Risk claimed by the proposer. Advisory only: the policy engine may raise it, never lower it.
    public var claimedRisk: RiskLevel?
    public var confidence: Double
    public var timeoutSeconds: Double
    public var rationale: String
    public var source: ProposalSource
    /// Provider call identifier (e.g. Claude `tool_use.id`, OpenAI `call_id`) for result routing.
    public var callID: String?
    public var batchID: UUID
    public var batchIndex: Int

    public init(id: UUID = UUID(), sessionID: UUID, taskID: UUID, generation: UInt64, observationVersion: UInt64,
                kind: ActionKind, target: ActionTarget = .none, targetApp: AppIdentity? = nil,
                preconditions: [Condition] = [], postconditions: [Condition] = [], claimedRisk: RiskLevel? = nil,
                confidence: Double = 1, timeoutSeconds: Double = 5, rationale: String = "",
                source: ProposalSource, callID: String? = nil, batchID: UUID = UUID(), batchIndex: Int = 0) {
        self.id = id
        self.sessionID = sessionID
        self.taskID = taskID
        self.generation = generation
        self.observationVersion = observationVersion
        self.kind = kind
        self.target = target
        self.targetApp = targetApp
        self.preconditions = preconditions
        self.postconditions = postconditions
        self.claimedRisk = claimedRisk
        self.confidence = confidence
        self.timeoutSeconds = timeoutSeconds
        self.rationale = rationale
        self.source = source
        self.callID = callID
        self.batchID = batchID
        self.batchIndex = batchIndex
    }

    /// Signature used for loop detection (same action on same target).
    public var loopSignature: String {
        let t: String
        switch target {
        case .element(let e): t = "e:\(e.id.raw)"
        case .point(let p): t = "p:\(Int(p.x / 8)),\(Int(p.y / 8))"
        case .none: t = "-"
        }
        return "\(kind.name)|\(t)|\(String(describing: kind).hashValue)"
    }
}

/// Outcome of attempting one proposal, reported back to strategies and providers.
public struct ActionOutcome: Codable, Sendable, Hashable {
    public enum Status: Codable, Sendable, Hashable {
        case executed
        case failed(String)
        case denied(String)
        case skipped(String)
        case stale(String)
        case cancelled
    }

    public var proposalID: UUID
    public var callID: String?
    public var kindName: String
    public var status: Status
    public var latencyMs: Double
    /// Encoded image for observe/zoom results (and optional auto-attached frames).
    public var image: EncodedImage?
    public var text: String?

    public init(proposalID: UUID, callID: String?, kindName: String, status: Status, latencyMs: Double = 0,
                image: EncodedImage? = nil, text: String? = nil) {
        self.proposalID = proposalID
        self.callID = callID
        self.kindName = kindName
        self.status = status
        self.latencyMs = latencyMs
        self.image = image
        self.text = text
    }

    public var succeeded: Bool { if case .executed = status { return true }; return false }
}

public struct EncodedImage: Codable, Sendable, Hashable {
    public var data: Data
    public var mediaType: String
    public var space: ImageSpace

    public init(data: Data, mediaType: String, space: ImageSpace) {
        self.data = data
        self.mediaType = mediaType
        self.space = space
    }

    public var base64: String { data.base64EncodedString() }
}

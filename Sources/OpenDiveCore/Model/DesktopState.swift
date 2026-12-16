import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct AppIdentity: Codable, Sendable, Hashable {
    public var bundleID: String?
    public var name: String
    public var pid: Int32

    public init(bundleID: String?, name: String, pid: Int32) {
        self.bundleID = bundleID
        self.name = name
        self.pid = pid
    }

    /// Case-insensitive match against a bundle identifier or display name.
    public func matches(_ query: String) -> Bool {
        let q = query.lowercased()
        if let b = bundleID?.lowercased(), b == q { return true }
        return name.lowercased() == q
    }
}

public struct WindowSnapshot: Codable, Sendable, Hashable {
    public var windowID: UInt32?
    public var title: String
    public var frame: CGRect
    public var appPID: Int32
    public var isFocused: Bool
    public var isModal: Bool

    public init(windowID: UInt32?, title: String, frame: CGRect, appPID: Int32, isFocused: Bool, isModal: Bool = false) {
        self.windowID = windowID
        self.title = title
        self.frame = frame
        self.appPID = appPID
        self.isFocused = isFocused
        self.isModal = isModal
    }
}

/// Stable identity of a UI element across observations. Derived from the owning process,
/// the role path from the window root, sibling index and label, so the same control keeps
/// its ID while the interface around it is unchanged.
public struct ElementID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let raw: String
    public init(_ raw: String) { self.raw = raw }
    public var description: String { raw }

    /// FNV-1a over the identity components.
    public static func derive(pid: Int32, path: String, label: String) -> ElementID {
        var h: UInt64 = 0xcbf29ce484222325
        for b in "\(pid)|\(path)|\(label)".utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return ElementID(String(h, radix: 36))
    }
}

/// A UI element as observed through the Accessibility API (or the simulator).
public struct UIElementSnapshot: Codable, Sendable, Hashable, Identifiable {
    public var id: ElementID
    /// Short per-observation index shown to models (e.g. `[12]`).
    public var ordinal: Int
    public var role: String
    public var subrole: String?
    public var title: String?
    public var label: String?
    public var value: String?
    public var help: String?
    public var placeholder: String?
    public var identifier: String?
    public var frame: CGRect?
    public var actions: [String]
    public var isEnabled: Bool
    public var isFocused: Bool
    public var isSelected: Bool
    /// Secure text fields: the value is never read and the element can never receive typed text.
    public var isSecure: Bool
    public var depth: Int
    public var parent: ElementID?
    public var pid: Int32
    /// Window z-order index (0 = frontmost window of the app); nil when unknown.
    public var window: Int?

    public init(id: ElementID, ordinal: Int, role: String, subrole: String? = nil, title: String? = nil,
                label: String? = nil, value: String? = nil, help: String? = nil, placeholder: String? = nil,
                identifier: String? = nil, frame: CGRect? = nil, actions: [String] = [], isEnabled: Bool = true,
                isFocused: Bool = false, isSelected: Bool = false, isSecure: Bool = false, depth: Int = 0,
                parent: ElementID? = nil, pid: Int32 = 0, window: Int? = nil) {
        self.id = id
        self.ordinal = ordinal
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.help = help
        self.placeholder = placeholder
        self.identifier = identifier
        self.frame = frame
        self.actions = actions
        self.isEnabled = isEnabled
        self.isFocused = isFocused
        self.isSelected = isSelected
        self.isSecure = isSecure
        self.depth = depth
        self.parent = parent
        self.pid = pid
        self.window = window
    }

    /// Best human-readable name for the element.
    public var displayName: String {
        for candidate in [title, label, placeholder, help, identifier] {
            if let c = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty { return c }
        }
        return ""
    }

    public static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXCell"]
    public static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuItem", "AXMenuBarItem",
        "AXLink", "AXTab", "AXTabButton", "AXDisclosureTriangle", "AXRow", "AXCell", "AXSwitch",
        "AXMenuButton", "AXSlider", "AXIncrementor", "AXColorWell", "AXSegment", "AXToolbarButton",
    ]

    public var isEditableText: Bool {
        !isSecure && (Self.editableRoles.contains(role) || subrole == "AXSearchField")
    }

    public var isActionable: Bool {
        Self.actionableRoles.contains(role) || actions.contains("AXPress") || isEditableText
    }

    public var center: CGPoint? { frame.map { CGPoint(x: $0.midX, y: $0.midY) } }
}

public struct OCRSpan: Codable, Sendable, Hashable {
    /// Untrusted spatial hint only. Never used as a source of action authority.
    public var nearControl: ElementID?
    public var text: String
    public var frame: CGRect
    public var confidence: Double

    public init(text: String, frame: CGRect, confidence: Double) {
        self.text = text
        self.frame = frame
        self.confidence = confidence
    }
}

/// Metadata about the most recent captured frame (the pixels themselves stay in the capture layer).
public struct FrameDescriptor: Codable, Sendable, Hashable {
    public var sequence: UInt64
    public var timestampNs: UInt64
    public var displayID: UInt32
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var perceptualHash: UInt64
    public var changeMagnitude: Double

    public init(sequence: UInt64, timestampNs: UInt64, displayID: UInt32, pixelWidth: Int, pixelHeight: Int,
                perceptualHash: UInt64, changeMagnitude: Double) {
        self.sequence = sequence
        self.timestampNs = timestampNs
        self.displayID = displayID
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.perceptualHash = perceptualHash
        self.changeMagnitude = changeMagnitude
    }
}

public enum PerceptionSource: String, Codable, Sendable, Hashable {
    case accessibility, ocr, frame, simulator
}

/// Unified, versioned representation of the desktop combining visual and semantic observations.
/// `version` is strictly monotonic per observer; every action proposal records the version it was
/// derived from so the validator can reject actions against a changed interface.
public struct DesktopState: Codable, Sendable {
    public var version: UInt64
    public var capturedAtNs: UInt64
    public var displays: [DisplayInfo]
    public var frontmostApp: AppIdentity?
    public var focusedWindow: WindowSnapshot?
    public var windows: [WindowSnapshot]
    public var elements: [UIElementSnapshot]
    public var ocr: [OCRSpan]
    public var frame: FrameDescriptor?
    /// False when the accessibility walk was truncated by element or time limits.
    public var accessibilityComplete: Bool
    public var sources: Set<PerceptionSource>
    /// Milliseconds spent producing this observation, by stage.
    public var timings: [String: Double]

    public init(version: UInt64, capturedAtNs: UInt64, displays: [DisplayInfo] = [], frontmostApp: AppIdentity? = nil,
                focusedWindow: WindowSnapshot? = nil, windows: [WindowSnapshot] = [], elements: [UIElementSnapshot] = [],
                ocr: [OCRSpan] = [], frame: FrameDescriptor? = nil, accessibilityComplete: Bool = true,
                sources: Set<PerceptionSource> = [], timings: [String: Double] = [:]) {
        self.version = version
        self.capturedAtNs = capturedAtNs
        self.displays = displays
        self.frontmostApp = frontmostApp
        self.focusedWindow = focusedWindow
        self.windows = windows
        self.elements = elements
        self.ocr = ocr
        self.frame = frame
        self.accessibilityComplete = accessibilityComplete
        self.sources = sources
        self.timings = timings
    }

    public func element(_ id: ElementID) -> UIElementSnapshot? { elements.first { $0.id == id } }

    public func element(ordinal: Int) -> UIElementSnapshot? { elements.first { $0.ordinal == ordinal } }

    public var focusedElement: UIElementSnapshot? { elements.first { $0.isFocused } }

    /// OCR associations are only evidence for risk and revalidation.
    /// They never resolve an action target or replace an Accessibility name.
    func recognizedLabels(at target: ActionTarget) -> [String] {
        guard !ocr.isEmpty else { return [] }
        let id: ElementID?
        switch target {
        case .element(let ref): id = ref.id
        case .point(let point): id = hitTest(point)?.id
        case .none: return []
        }
        guard let id else { return [] }
        return ocr.filter { $0.nearControl == id }.map(\.text)
    }

    /// Topmost element whose frame contains a point (deepest wins, then later in document order).
    /// The element a click at `p` would reach: frontmost window first, then the deepest element.
    public func hitTest(_ p: CGPoint) -> UIElementSnapshot? {
        let hits = elements.enumerated().filter { $0.element.frame?.contains(p) == true }
        guard let front = hits.map({ $0.element.window ?? Int.max }).min() else { return nil }
        return hits.filter { ($0.element.window ?? Int.max) == front }
            .max { a, b in a.element.depth == b.element.depth ? a.offset < b.offset : a.element.depth < b.element.depth }?
            .element
    }

    /// Fraction of actionable elements that carry a usable name: a proxy for how well the
    /// semantic (accessibility) path can ground targets in this application.
    public var semanticCoverage: Double {
        let actionable = elements.filter(\.isActionable)
        guard !actionable.isEmpty else { return 0 }
        return Double(actionable.filter { !$0.displayName.isEmpty || $0.isEditableText }.count) / Double(actionable.count)
    }

    /// All visible text (labels, values, OCR) — untrusted content.
    public var visibleText: [String] {
        var out: [String] = []
        for e in elements where !e.isSecure {
            if !e.displayName.isEmpty { out.append(e.displayName) }
            if let v = e.value, !v.isEmpty { out.append(v) }
        }
        out.append(contentsOf: ocr.map(\.text))
        return out
    }

    /// Structural fingerprint of the semantic state used to detect interface change.
    public var semanticFingerprint: UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        func mix(_ s: String) { for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 } }
        mix(frontmostApp?.bundleID ?? frontmostApp?.name ?? "")
        mix(focusedWindow?.title ?? "")
        for e in elements {
            mix(e.id.raw); mix(e.role); mix(e.value ?? ""); mix(e.isEnabled ? "1" : "0")
        }
        return h
    }
}

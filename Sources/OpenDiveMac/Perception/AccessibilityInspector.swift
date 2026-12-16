import Foundation
import AppKit
import ApplicationServices
import OpenDiveCore

/// Reads the accessibility tree of an application into `UIElementSnapshot`s.
///
/// Bounded by element count, depth and a wall-clock budget, using batched attribute reads
/// (`AXUIElementCopyMultipleAttributeValues`) and a short messaging timeout so a hung app cannot
/// stall perception. Secure text fields are reported without their value.
public final class AccessibilityInspector: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public var windows: [WindowSnapshot]
        public var elements: [UIElementSnapshot]
        public var complete: Bool
        public var elapsedMs: Double
    }

    private let lock = NSLock()
    /// Live AX references for the latest snapshot, used by the backend to act semantically.
    private var registry: [ElementID: AXUIElement] = [:]
    private let clock = SystemMonotonicClock()

    public init() {}

    public static var isTrusted: Bool { AXIsProcessTrusted() }

    public func element(for id: ElementID) -> AXUIElement? { lock.withLock { registry[id] } }

    static let attributes: [String] = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
        kAXHelpAttribute, kAXPlaceholderValueAttribute, kAXIdentifierAttribute, kAXPositionAttribute, kAXSizeAttribute,
        kAXEnabledAttribute, kAXFocusedAttribute, kAXSelectedAttribute, kAXChildrenAttribute,
    ]

    public func snapshot(pid: pid_t, maxElements: Int = 800, maxDepth: Int = 30, budgetMs: Double = 250) -> Snapshot {
        let t0 = clock.nowNs()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var elements: [UIElementSnapshot] = []
        var windows: [WindowSnapshot] = []
        var reg: [ElementID: AXUIElement] = [:]
        var complete = true
        var ordinal = 1

        let focusedWindow: AXUIElement? = copy(app, kAXFocusedWindowAttribute)
        let focusedElement: AXUIElement? = copy(app, kAXFocusedUIElementAttribute)
        var roots: [AXUIElement] = (copy(app, kAXWindowsAttribute) as [AXUIElement]?) ?? []
        if let fw = focusedWindow, !roots.contains(where: { CFEqual($0, fw) }) { roots.insert(fw, at: 0) }
        if let mb: AXUIElement = copy(app, kAXMenuBarAttribute) { roots.append(mb) }

        var zIndex = 0
        func visit(_ el: AXUIElement, depth: Int, path: String, parent: ElementID?) {
            guard elements.count < maxElements, depth <= maxDepth else { complete = false; return }
            if clock.nowNs().msSince(t0) > budgetMs { complete = false; return }
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, Self.attributes as CFArray, [], &values) == .success,
                  let arr = values as? [AnyObject], arr.count == Self.attributes.count else { return }
            func str(_ i: Int) -> String? {
                let v = arr[i]
                if let s = v as? String { return s.isEmpty ? nil : s }
                if let n = v as? NSNumber, i == 4 { return n.stringValue }
                return nil
            }
            func bool(_ i: Int) -> Bool? { (arr[i] as? NSNumber)?.boolValue }
            let role = str(0) ?? "AXUnknown"
            let subrole = str(1)
            let secure = subrole == "AXSecureTextField"
            var frame: CGRect?
            if CFGetTypeID(arr[8]) == AXValueGetTypeID(), CFGetTypeID(arr[9]) == AXValueGetTypeID() {
                var p = CGPoint.zero, s = CGSize.zero
                AXValueGetValue(arr[8] as! AXValue, .cgPoint, &p)
                AXValueGetValue(arr[9] as! AXValue, .cgSize, &s)
                if s.width > 0 && s.height > 0 { frame = CGRect(origin: p, size: s) }
            }
            let title = str(2), label = str(3)
            let key = "\(path)/\(role)[\(title ?? label ?? str(7) ?? "")]"
            let id = ElementID.derive(pid: pid, path: key, label: "")
            var actions: CFArray?
            AXUIElementCopyActionNames(el, &actions)
            let isFocused = bool(11) ?? (focusedElement.map { CFEqual($0, el) } ?? false)
            let snap = UIElementSnapshot(
                id: id, ordinal: ordinal, role: role, subrole: subrole, title: title, label: label,
                value: secure ? nil : (arr[4] as? String ?? str(4)), help: str(5), placeholder: str(6), identifier: str(7), frame: frame,
                actions: (actions as? [String]) ?? [], isEnabled: bool(10) ?? true, isFocused: isFocused,
                isSelected: bool(12) ?? false, isSecure: secure, depth: depth, parent: parent, pid: pid, window: zIndex)
            ordinal += 1
            elements.append(snap)
            reg[id] = el
            if role == kAXWindowRole as String || role == "AXSheet" {
                windows.append(WindowSnapshot(windowID: nil, title: title ?? "", frame: frame ?? .zero, appPID: pid,
                                              isFocused: focusedWindow.map { CFEqual($0, el) } ?? false,
                                              isModal: role == "AXSheet" || subrole == "AXDialog" || subrole == "AXSystemDialog"))
            }
            guard let kids = arr[13] as? [AXUIElement] else { return }
            for (i, k) in kids.enumerated() { visit(k, depth: depth + 1, path: "\(key)/\(i)", parent: id) }
        }
        // Roots are ordered front to back (focused window first, then AXWindows order, menu bar last).
        for (i, r) in roots.enumerated() { zIndex = i; visit(r, depth: 1, path: "\(pid)/\(i)", parent: nil) }
        lock.withLock { registry = reg }
        return Snapshot(windows: windows, elements: elements, complete: complete, elapsedMs: clock.nowNs().msSince(t0))
    }

    func copy<T>(_ el: AXUIElement, _ attr: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? T
    }

    // MARK: Semantic actions

    public func press(_ id: ElementID) throws {
        guard let el = element(for: id) else { throw PlatformError("element is no longer available") }
        let r = AXUIElementPerformAction(el, kAXPressAction as CFString)
        guard r == .success else { throw PlatformError("AXPress failed (\(r.rawValue))") }
    }

    public func setValue(_ id: ElementID, _ value: String) throws {
        guard let el = element(for: id) else { throw PlatformError("element is no longer available") }
        let r = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, value as CFString)
        guard r == .success else { throw PlatformError("setting the value failed (\(r.rawValue))") }
    }

    public func focus(_ id: ElementID) throws {
        guard let el = element(for: id) else { throw PlatformError("element is no longer available") }
        let r = AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard r == .success else { throw PlatformError("focusing failed (\(r.rawValue))") }
    }

    public func isSettable(_ id: ElementID) -> Bool {
        guard let el = element(for: id) else { return false }
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    }
}

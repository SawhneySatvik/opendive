import Foundation
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import OpenDiveCore

/// Marker placed in `eventSourceUserData` of every synthesized event so the intervention monitor
/// can distinguish agent input from the user's own.
public let OpenDiveEventMarker: Int64 = 0x4F44_4956_4531  // "ODIVE1"

/// Executes authorized actions on macOS: accessibility actions first (no cursor movement, robust
/// to layout), synthesized CGEvents otherwise. Checks the execution gate before *every* primitive
/// event so a stop lands between keystrokes, not after a batch.
public final class MacActionBackend: ActionBackend, @unchecked Sendable {
    let ax: AccessibilityInspector
    private let source: CGEventSource?
    public var interKeyDelayMs: Double = 4
    /// Called before pointer motion so the UI can animate the agent cursor.
    public var onPointer: (@Sendable (CGPoint, Double) -> Void)?

    public init(ax: AccessibilityInspector) {
        self.ax = ax
        self.source = CGEventSource(stateID: .hidSystemState)
        source?.userData = OpenDiveEventMarker
    }

    public static var canPostEvents: Bool { CGPreflightPostEventAccess() }

    public func execute(_ action: AuthorizedAction, gate: ExecutionGate, cursor: CursorMotion) async throws -> BackendReport {
        let p = action.proposal
        try gate.check()
        switch p.kind {
        case .press:
            if case .element(let ref) = p.target, (try? ax.press(ref.id)) != nil { return BackendReport(semantic: true, detail: "") }
            try await click(p.target, button: .left, count: 1, modifiers: [], gate: gate, cursor: cursor)
            return BackendReport(semantic: false, detail: "AXPress unavailable; clicked")
        case .setValue(let v):
            guard case .element(let ref) = p.target else { throw PlatformError("set value needs an element") }
            if ax.isSettable(ref.id), (try? ax.setValue(ref.id, v)) != nil { return BackendReport(semantic: true, detail: "") }
            // Never synthesize Select All and type into a popup or slider when
            // AX rejects a requested value. Focus may still belong to the app.
            guard UIElementSnapshot.editableRoles.contains(ref.role) else {
                throw PlatformError("This control does not support direct value changes.")
            }
            // Fallback: focus, select all, type.
            try await click(p.target, button: .left, count: 1, modifiers: [], gate: gate, cursor: cursor)
            try await key(KeyCombo(key: "a", modifiers: [.command]), gate: gate)
            try await type(v, gate: gate)
            return BackendReport(semantic: false, detail: "value not settable; typed")
        case .focus:
            guard case .element(let ref) = p.target else { throw PlatformError("focus needs an element") }
            if (try? ax.focus(ref.id)) != nil { return BackendReport(semantic: true, detail: "") }
            try await click(p.target, button: .left, count: 1, modifiers: [], gate: gate, cursor: cursor)
            return BackendReport(semantic: false, detail: "focused by click")
        case .click(let b, let n, let m):
            try await click(p.target, button: b, count: n, modifiers: m, gate: gate, cursor: cursor)
        case .moveMouse:
            guard let pt = p.target.point else { throw PlatformError("move needs a point") }
            try await glide(to: pt, cursor: cursor, gate: gate)
        case .drag(let to, let m):
            guard let from = p.target.point else { throw PlatformError("drag needs a start point") }
            try await drag(from: from, to: to, modifiers: m, cursor: cursor, gate: gate)
        case .mouseDown:
            post(mouse: .leftMouseDown, at: currentLocation(), button: .left)
        case .mouseUp:
            post(mouse: .leftMouseUp, at: currentLocation(), button: .left)
        case .scroll(let dx, let dy, let m):
            if let pt = p.target.point { try await glide(to: pt, cursor: cursor, gate: gate) }
            for _ in 0..<max(abs(dx), abs(dy)) {
                try gate.check()
                let e = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2,
                                wheel1: Int32(dy == 0 ? 0 : (dy > 0 ? -1 : 1)), wheel2: Int32(dx == 0 ? 0 : (dx > 0 ? -1 : 1)), wheel3: 0)
                e?.flags = flags(m)
                e?.post(tap: .cghidEventTap)
                try await Task.sleep(nanoseconds: 12_000_000)
            }
        case .typeText(let t):
            try await type(t, gate: gate)
        case .keyPress(let combo, let n):
            for _ in 0..<max(1, n) { try await key(combo, gate: gate) }
        case .holdKey(let combo, let s):
            guard let code = Self.keyCode(combo.key) else { throw PlatformError("unknown key \(combo.key)") }
            postKey(code, down: true, flags: flags(combo.modifiers))
            let end = Date().addingTimeInterval(s)
            while Date() < end {
                do { try gate.check() } catch { postKey(code, down: false, flags: []); throw error }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            postKey(code, down: false, flags: [])
        case .activateApp(let name):
            try await activate(name, gate: gate)
            return BackendReport(semantic: true, detail: "")
        case .wait, .observe, .zoom, .annotate, .clearAnnotations:
            break
        }
        return BackendReport(semantic: false, detail: "")
    }

    // MARK: Pointer

    func currentLocation() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

    func resolve(_ t: ActionTarget) throws -> CGPoint {
        switch t {
        case .point(let p): return p
        case .element(let ref):
            guard let f = ref.frame else { throw PlatformError("element \"\(ref.name)\" has no on-screen frame") }
            return CGPoint(x: f.midX, y: f.midY)
        case .none: return currentLocation()
        }
    }

    func glide(to target: CGPoint, cursor: CursorMotion, gate: ExecutionGate) async throws {
        let start = currentLocation()
        let ms = cursor.glideMs
        onPointer?(target, ms)
        let steps = max(1, Int(ms / 8))
        for i in 1...steps {
            try gate.check()
            let t = Double(i) / Double(steps)
            let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2  // ease-in-out cubic
            let p = CGPoint(x: start.x + (target.x - start.x) * e, y: start.y + (target.y - start.y) * e)
            post(mouse: .mouseMoved, at: p, button: .left)
            if steps > 1 { try await Task.sleep(nanoseconds: 8_000_000) }
        }
    }

    func click(_ target: ActionTarget, button: MouseButton, count: Int, modifiers: [KeyModifier], gate: ExecutionGate, cursor: CursorMotion) async throws {
        let p = try resolve(target)
        try await glide(to: p, cursor: cursor, gate: gate)
        let (down, up): (CGEventType, CGEventType) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp)
        case .right: (.rightMouseDown, .rightMouseUp)
        case .middle: (.otherMouseDown, .otherMouseUp)
        }
        for n in 1...max(1, count) {
            try gate.check()
            post(mouse: down, at: p, button: button, clickState: n, flags: flags(modifiers))
            post(mouse: up, at: p, button: button, clickState: n, flags: flags(modifiers))
            if n < count { try await Task.sleep(nanoseconds: 30_000_000) }
        }
    }

    func drag(from: CGPoint, to: CGPoint, modifiers: [KeyModifier], cursor: CursorMotion, gate: ExecutionGate) async throws {
        try await glide(to: from, cursor: cursor, gate: gate)
        post(mouse: .leftMouseDown, at: from, button: .left, flags: flags(modifiers))
        let steps = 24
        do {
            for i in 1...steps {
                try gate.check()
                let t = Double(i) / Double(steps)
                post(mouse: .leftMouseDragged, at: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), button: .left, flags: flags(modifiers))
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        } catch {
            post(mouse: .leftMouseUp, at: currentLocation(), button: .left)  // never leave the button held
            throw error
        }
        post(mouse: .leftMouseUp, at: to, button: .left, flags: flags(modifiers))
    }

    func post(mouse type: CGEventType, at p: CGPoint, button: MouseButton, clickState: Int = 1, flags: CGEventFlags = []) {
        let b: CGMouseButton = switch button { case .left: .left; case .right: .right; case .middle: .center }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: b) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        e.setIntegerValueField(.eventSourceUserData, value: OpenDiveEventMarker)
        if !flags.isEmpty { e.flags = flags }
        e.post(tap: .cghidEventTap)
    }

    // MARK: Keyboard

    func type(_ text: String, gate: ExecutionGate) async throws {
        // Respect protected input: never synthesize keystrokes while secure input is active.
        if IsSecureEventInputEnabled() { throw PlatformError("secure keyboard entry is active; typing refused") }
        for ch in text {
            try gate.check()
            if ch == "\n" { try await key(KeyCombo(key: "return"), gate: gate); continue }
            if ch == "\t" { try await key(KeyCombo(key: "tab"), gate: gate); continue }
            let units = Array(String(ch).utf16)
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                e.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                e.setIntegerValueField(.eventSourceUserData, value: OpenDiveEventMarker)
                e.post(tap: .cghidEventTap)
            }
            if interKeyDelayMs > 0 { try await Task.sleep(nanoseconds: Durations.ns(ms: interKeyDelayMs)) }
        }
    }

    func key(_ combo: KeyCombo, gate: ExecutionGate) async throws {
        try gate.check()
        guard let code = Self.keyCode(combo.key) else { throw PlatformError("unknown key \(combo.key)") }
        let f = flags(combo.modifiers)
        postKey(code, down: true, flags: f)
        postKey(code, down: false, flags: f)
        try await Task.sleep(nanoseconds: 6_000_000)
    }

    func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        e.flags = flags
        e.setIntegerValueField(.eventSourceUserData, value: OpenDiveEventMarker)
        e.post(tap: .cghidEventTap)
    }

    func flags(_ m: [KeyModifier]) -> CGEventFlags {
        var f: CGEventFlags = []
        for x in m {
            switch x {
            case .command: f.insert(.maskCommand)
            case .control: f.insert(.maskControl)
            case .option: f.insert(.maskAlternate)
            case .shift: f.insert(.maskShift)
            case .function: f.insert(.maskSecondaryFn)
            }
        }
        return f
    }

    static func keyCode(_ k: String) -> CGKeyCode? {
        let named: [String: Int] = [
            "return": kVK_Return, "tab": kVK_Tab, "space": kVK_Space, "delete": kVK_Delete, "forwarddelete": kVK_ForwardDelete,
            "escape": kVK_Escape, "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
            "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8,
            "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G,
            "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N,
            "o": kVK_ANSI_O, "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T, "u": kVK_ANSI_U,
            "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6,
            "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9, "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket,
            "]": kVK_ANSI_RightBracket, ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
        ]
        return named[k.lowercased()].map { CGKeyCode($0) }
    }

    // MARK: Apps

    func activate(_ name: String, gate: ExecutionGate) async throws {
        let running = await MainActor.run { NSWorkspace.shared.runningApplications.first { $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame } }
        if let r = running {
            _ = try await MainActor.run { try gate.check(); return r.activate() }
            return
        }
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        guard let url = dirs.map({ URL(fileURLWithPath: $0).appendingPathComponent("\(name).app") })
            .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            throw PlatformError("application \"\(name)\" not found")
        }
        let cfg = NSWorkspace.OpenConfiguration()
        try gate.check()
        cfg.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg)
    }
}

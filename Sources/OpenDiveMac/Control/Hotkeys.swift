import Foundation
import Carbon.HIToolbox
import OpenDiveCore

/// System-wide hotkeys through Carbon `RegisterEventHotKey` (works without Accessibility or
/// Input Monitoring permission). Handlers run on the main thread.
@MainActor
public final class HotkeyCenter {
    public static let shared = HotkeyCenter()

    public struct Hotkey: Codable, Sendable, Hashable, CustomStringConvertible {
        public var key: String
        public var modifiers: [KeyModifier]
        public init(key: String, modifiers: [KeyModifier]) { self.key = key; self.modifiers = modifiers }
        public init?(_ s: String) {
            guard let c = KeyCombo.parse(s) else { return nil }
            key = c.key; modifiers = c.modifiers
        }
        public var description: String {
            let sym: [KeyModifier: String] = [.control: "⌃", .option: "⌥", .shift: "⇧", .command: "⌘", .function: "fn"]
            let order: [KeyModifier] = [.control, .option, .shift, .command, .function]
            return order.filter(modifiers.contains).compactMap { sym[$0] }.joined() + (key == "space" ? "Space" : key.uppercased())
        }
    }

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: () -> Void] = [:]
    private var releases: [UInt32: () -> Void] = [:]
    private var nextID: UInt32 = 1
    private var installed = false

    @discardableResult
    public func register(_ hk: Hotkey, action: @escaping () -> Void, onRelease: (() -> Void)? = nil) -> UInt32? {
        installIfNeeded()
        guard let code = MacActionBackendKeyCodes.code(hk.key) else { return nil }
        var mods: UInt32 = 0
        for m in hk.modifiers {
            switch m {
            case .command: mods |= UInt32(cmdKey)
            case .control: mods |= UInt32(controlKey)
            case .option: mods |= UInt32(optionKey)
            case .shift: mods |= UInt32(shiftKey)
            case .function: break
            }
        }
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(code), mods, EventHotKeyID(signature: OSType(0x4F444956), id: id), GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        refs[id] = ref
        actions[id] = action
        if let onRelease { releases[id] = onRelease }
        return id
    }

    public func unregisterAll() {
        for (_, r) in refs { UnregisterEventHotKey(r) }
        refs = [:]
        actions = [:]
        releases = [:]
    }

    fileprivate func fire(_ id: UInt32, released: Bool) { released ? releases[id]?() : actions[id]?() }

    private func installIfNeeded() {
        guard !installed else { return }
        installed = true
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated { HotkeyCenter.shared.fire(id, released: released) }
            return noErr
        }, 2, &specs, nil, nil)
    }
}

enum MacActionBackendKeyCodes {
    static func code(_ key: String) -> CGKeyCode? { MacActionBackend.keyCode(key) }
}

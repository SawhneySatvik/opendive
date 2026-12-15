import AppKit
import OpenDiveCore
import OpenDiveMac

@MainActor
enum HotkeyBinder {
    static func apply(_ model: AppModel) {
        let c = HotkeyCenter.shared
        c.unregisterAll()
        let hk = model.settings.hotkeys
        if let h = HotkeyCenter.Hotkey(hk.summon) {
            c.register(h, action: { PanelController.shared.toggle() })
        }
        if let h = HotkeyCenter.Hotkey(hk.emergencyStop) {
            c.register(h, action: { model.stop(reason: "emergency stop hotkey") })
        }
        if let h = HotkeyCenter.Hotkey(hk.pushToTalk) {
            c.register(h, action: {
                if model.settings.voice.holdToTalk { model.startListening() } else { model.toggleListening() }
            }, onRelease: {
                if model.settings.voice.holdToTalk { model.voice.finish() }
            })
        }
    }
}

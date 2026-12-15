import AppKit
import SwiftUI
import OpenDiveCore

/// Floating command bar: a non-activating glass panel that keeps the user's app frontmost
/// while accepting typing.
final class CommandPanel: NSPanel {
    var anchorTop: CGFloat?

    init(content: NSView) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 680, height: 120),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .borderless], backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
        contentView = content
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Grow downward from a fixed top edge as content appears.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var r = frameRect
        if let top = anchorTop { r.origin.y = top - r.height }
        super.setFrame(r, display: flag)
    }

    override func cancelOperation(_ sender: Any?) {
        Task { @MainActor in
            if AppModel.shared.isRunning { AppModel.shared.stop(reason: "Escape in the command bar") } else { PanelController.shared.hide() }
        }
    }
}

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    static let shared = PanelController()
    private var panel: CommandPanel?
    private(set) var visible = false

    private func make() -> CommandPanel {
        let model = AppModel.shared
        let root = CommandBarView().environment(model)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        let p = CommandPanel(content: host)
        p.delegate = self
        return p
    }

    func toggle() { visible ? hide() : show() }

    func show() {
        let p = panel ?? make()
        panel = p
        position(p)
        if !visible {
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = AppModel.shared.theme.reduceMotion ? 0.01 : 0.16
                p.animator().alphaValue = 1
            }
        }
        p.makeKey()
        visible = true
        NotificationCenter.default.post(name: .openDiveFocusInput, object: nil)
    }

    func hide() {
        guard let p = panel, visible else { return }
        if AppModel.shared.voice.deadline != nil { AppModel.shared.voice.cancel() }
        AppModel.shared.cancelPreview()
        visible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = AppModel.shared.theme.reduceMotion ? 0.01 : 0.14
            p.animator().alphaValue = 0
        }, completionHandler: { Task { @MainActor in if !self.visible { p.orderOut(nil) } } })
    }

    private func position(_ p: CommandPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        let w = CGFloat(AppModel.shared.settings.appearance.panelWidth)
        let h = max(p.frame.height, 80)
        let x = vf.midX - w / 2
        let top: CGFloat
        switch AppModel.shared.settings.appearance.panelPlacement {
        case .top: top = vf.maxY - vf.height * 0.12
        case .center: top = vf.midY + vf.height * 0.18
        case .bottom: top = vf.minY + vf.height * 0.42
        }
        p.anchorTop = top
        p.setFrame(NSRect(x: x, y: top - h, width: w, height: h), display: true)
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor in
            let m = AppModel.shared
            if !m.isRunning && m.confirmation == nil && !m.voice.listening && m.activity.isEmpty { self.hide() }
        }
    }
}

extension Notification.Name {
    static let openDiveFocusInput = Notification.Name("OpenDiveFocusInput")
}

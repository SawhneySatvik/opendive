import AppKit
import SwiftUI
import OpenDiveCore

/// Developer tool: renders the app's views to PNGs offscreen (no screen-recording permission
/// needed) by driving real tasks in the sandbox. Requires OPENDIVE_HOME so it never touches
/// the user's settings.  Usage: OPENDIVE_HOME=/tmp/od OpenDive --snapshot=/tmp/shots
@MainActor
enum Snapshots {
    static func run(to dir: URL) {
        guard ProcessInfo.processInfo.environment["OPENDIVE_HOME"] != nil else {
            print("snapshot mode requires OPENDIVE_HOME"); exit(2)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task {
            let m = AppModel.shared
            m.settings.onboardingComplete = true
            try? await Task.sleep(nanoseconds: 300_000_000)
            if CommandLine.arguments.contains("--demo") {
                await demo(m, dir: dir)
                exit(0)
            }
            shot(CommandBarView(), "01-command-idle", width: 680, dir: dir)
            shot(MenuBarView(), "02-menubar", width: 392, dir: dir)
            shot(MenuBarView(), "menu-light", width: 392, dir: dir, light: true)
            // MOCK icon previews, without activating the microphone or requiring live permissions.
            for state in CompanionState.allCases {
                m.snapshotState = state
                shot(MenuBarView(), "mock-menu-\(state.rawValue)", width: 392, dir: dir)
            }
            m.snapshotState = nil

            // A full task in the sandbox through the adaptive architecture (rules only when no models are configured).
            m.mode = .copilot
            m.target = .sandbox
            m.start("Open Signup, set Name to Ada Lovelace, set Email to ada@example.com and click Create Account")
            try? await Task.sleep(for: .milliseconds(250))
            shot(MenuBarView(), "menu-running", width: 392, dir: dir)
            while m.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            shot(MenuBarView(), "menu-result", width: 392, dir: dir)
            shot(CommandBarView(), "03-command-done", width: 680, dir: dir)
            shot(SandboxView(), "04-sandbox", width: 1100, height: 720, dir: dir)
            shot(InspectorView(initial: .timeline), "05-inspector-timeline", width: 1000, height: 600, dir: dir)
            shot(InspectorView(initial: .routing), "06-inspector-routing", width: 1000, height: 600, dir: dir)

            // A consequential action: the confirmation card.
            m.start("Open Mail, click New Message, set To to dana@example.com and click Send")
            for _ in 0..<100 where m.confirmation == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            shot(CommandBarView(), "07-command-confirm", width: 680, dir: dir)
            shot(SandboxView(), "08-sandbox-confirm", width: 1100, height: 720, dir: dir)
            shot(MenuBarView(), "menu-confirm", width: 392, dir: dir)
            m.resolveConfirmation(false)
            while m.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }

            // Assist mode: annotations only.
            m.resetSandbox()
            m.mode = .assist
            m.start("Click Budget.numbers")
            while m.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 900_000_000)
            shot(SandboxView(), "09-sandbox-assist", width: 1100, height: 720, dir: dir)
            shot(CommandBarView(), "10-command-assist", width: 680, dir: dir)

            for (i, p) in [SettingsPane.models, .general, .appearance, .privacy, .execution, .permissions].enumerated() {
                shot(SettingsView(initial: p), String(format: "%02d-settings-%@", 11 + i, p.rawValue), width: 880, height: 640, dir: dir)
            }
            shot(OnboardingView(), "17-onboarding", width: 620, height: 500, dir: dir)
            print("snapshots written to \(dir.path)")
            exit(0)
        }
    }

    /// Export only this SwiftUI hierarchy, never pixels from the user's desktop.
    static func demo(_ m: AppModel, dir: URL) async {
        let command = "Open Signup, set Name to Ada Lovelace, set Email to ada@example.com and click Create Account"
        m.target = .sandbox
        m.mode = .copilot
        m.architectureOverride = .deterministic
        m.settings.safety.previewForms = false
        m.settings.privacy.keepHistory = false
        m.settings.voice.speakReplies = false
        let content = VStack(spacing: 0) {
            DemoBanner(command: command)
            SandboxView()
        }.environment(m).environment(\.theme, m.theme).frame(width: 960, height: 680).background(Color.black)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(x: 0, y: 0, width: 960, height: 680)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = host
        let start = Date()
        var started = false, frame = 0, last = 0.0
        var finish: Date?
        var sequence = "ffconcat version 1.0\n"
        while Date().timeIntervalSince(start) < 20 {
            if !started && Date().timeIntervalSince(start) > 1 {
                m.start(command)
                started = true
            }
            if started && !m.isRunning && finish == nil { finish = Date() }
            host.layoutSubtreeIfNeeded()
            let time = Date().timeIntervalSince(start)
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                let file = String(format: "frame-%04d.jpg", frame)
                let image = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
                try? image?.write(to: dir.appendingPathComponent(file))
                if frame > 0 { sequence += "duration \(time - last)\n" }
                sequence += "file '\(file)'\n"
                last = time
                frame += 1
            }
            if let finish, Date().timeIntervalSince(finish) > 2 { break }
            try? await Task.sleep(for: .milliseconds(60))
        }
        guard m.summary?.outcome == .completed, frame > 4 else { print("Practice demo failed"); exit(1) }
        try? sequence.write(to: dir.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
        print("Practice desktop · \(frame) frames · \(last) seconds")
    }

    static func shot<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat? = nil, dir: URL, light: Bool = false) {
        let m = AppModel.shared
        let content = ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.12, green: 0.14, blue: 0.24), Color(red: 0.22, green: 0.16, blue: 0.3)], startPoint: .topLeading, endPoint: .bottomTrailing)
            view.environment(m).environment(\.theme, m.theme).padding(height == nil ? 24 : 0)
        }
        let host = NSHostingView(rootView: content.frame(width: width + (height == nil ? 48 : 0), height: height))
        host.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let size = height.map { CGSize(width: width, height: $0) } ?? host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(name + ".png"))
        win.contentView = nil
    }
}

private struct DemoBanner: View {
    @Environment(AppModel.self) private var model
    let command: String
    var body: some View {
        HStack(spacing: 15) {
            AgentOrb(active: model.isRunning, listening: false, state: model.companion).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 5) {
                Text("OpenDive   /   Practice run   /   Rules only").font(.callout.bold()).foregroundStyle(.cyan)
                Text(command).font(.system(size: 15, weight: .medium))
            }
            Spacer()
            Label(model.companion.label, systemImage: model.companion.symbol).font(.headline)
        }.padding(20).foregroundStyle(.white)
    }
}

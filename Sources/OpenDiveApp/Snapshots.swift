import AppKit
import SwiftUI
import OpenDiveCore
import OpenDiveMac

/// Developer tool: renders the app's views to PNGs offscreen (no screen-recording permission
/// needed) by driving real tasks in the sandbox. Requires OPENDIVE_HOME so it never touches
/// the user's settings.  Usage: OPENDIVE_HOME=/tmp/od OpenDive --snapshot=/tmp/shots
@MainActor
enum Snapshots {
    /// Frames captured so far in --film mode; steps wait on it so every state is recorded in order.
    static var filmCaptured = 0
    static func filmWait(frames: Int) async {
        let target = filmCaptured + frames
        while filmCaptured < target { try? await Task.sleep(for: .milliseconds(15)) }
    }

    /// Offline release check. Exercise preview generation and the practice runtime
    /// separately. Never approve a pending plan or a confirmation in the UI.
    static func checkPractice(_ m: AppModel) async {
        m.target = .sandbox
        m.mode = .copilot
        m.input = ScenarioSuite.firstPracticeTask
        m.reviewWithRules()
        guard let preview = m.preview, preview.steps.count == 3, preview.target == .sandbox,
              !m.isRunning, await m.sandbox.check(.logLacks("note:new")) else { exit(3) }
        m.cancelPreview()
        let task = RunRequest(instruction: preview.instruction, mode: .copilot, target: .sandbox, reviewedPlan: true)
        let result = await m.runtime.run(task, surface: HeadlessSurface(confirmPolicy: .deny), sandbox: m.sandbox) { _ in }
        guard let report = result.report, report.outcome == .completed, report.actionsExecuted == 3,
              report.modelCalls == 0, report.confirmationsRequested == 0, result.architecture == .deterministic,
              await m.sandbox.check(.logContains("note:new")), await m.sandbox.check(.value("n.body", "Demo moved to 4"))
        else { exit(4) }
        print("Practice verified · 3 steps · 0 model calls · \(Int(report.durationMs.rounded())) ms")
    }

    static func run(to dir: URL) {
        guard ProcessInfo.processInfo.environment["OPENDIVE_HOME"] != nil else {
            print("snapshot mode requires OPENDIVE_HOME"); exit(2)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task {
            let m = AppModel.shared
            if CommandLine.arguments.contains("--check-practice") {
                await checkPractice(m)
                exit(0)
            }
            m.settings.onboardingComplete = true
            try? await Task.sleep(nanoseconds: 300_000_000)
            if CommandLine.arguments.contains("--demo") {
                await demo(m, dir: dir)
                exit(0)
            }
            if CommandLine.arguments.contains("--film") {
                await film(m, dir: dir)
                exit(0)
            }
            shot(CommandBarView(), "01-command-idle", width: 680, dir: dir)
            shot(CommandBarView(), "command-light", width: 680, dir: dir, light: true)
            shot(MenuBarView(), "02-menubar", width: 360, dir: dir)
            shot(MenuBarView(), "menu-light", width: 360, dir: dir, light: true)
            m.input = ScenarioSuite.firstPracticeTask
            shot(CommandBarView(), "draft-rules", width: 680, dir: dir, light: true)
            shot(MenuBarView(), "draft-menu", width: 360, dir: dir)
            m.reviewWithRules()
            shot(CommandBarView(), "review-rules", width: 680, dir: dir, light: true)
            shot(MenuBarView(), "review-menu", width: 360, dir: dir)
            m.cancelPreview()
            m.input = ""
            // MOCK icon previews, without activating the microphone or requiring live permissions.
            for state in CompanionState.allCases {
                m.snapshotState = state
                m.voice.previewSpeech(listening: state == .listening)
                shot(MenuBarView(), "mock-menu-\(state.rawValue)", width: 360, dir: dir)
            }
            m.snapshotState = nil
            m.voice.previewSpeech(listening: true)
            shot(CommandBarView(), "mock-listening", width: 680, dir: dir)
            let previousPrivacy = m.settings.privacy
            m.settings.privacy.localOnly = false
            m.voice.previewSpeech(transcribing: true)
            shot(MenuBarView(), "mock-transcribing", width: 360, dir: dir)
            m.voice.previewSpeech()
            m.settings.privacy = previousPrivacy
            for light in [true, false] {
                let suffix = light ? "light" : "dark"
                shot(CursorStudy(), "mock-pointer-\(suffix)", width: 640, height: 310, dir: dir, light: light)
                shot(SettingsView(initial: .voice), "voice-\(suffix)", width: 880, height: 640, dir: dir, light: light)
            }

            // A full task in the sandbox through the adaptive architecture (rules only when no models are configured).
            m.mode = .copilot
            m.target = .sandbox
            m.start("Open Signup, set Name to Ada Lovelace, set Email to ada@example.com and click Create Account")
            try? await Task.sleep(for: .milliseconds(250))
            shot(MenuBarView(), "menu-running", width: 360, dir: dir)
            while m.isRunning { try? await Task.sleep(nanoseconds: 50_000_000) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            shot(MenuBarView(), "menu-result-light", width: 360, dir: dir, light: true)
            shot(MenuBarView(), "menu-result", width: 360, dir: dir)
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
            shot(MenuBarView(), "menu-confirm-light", width: 360, dir: dir, light: true)
            shot(MenuBarView(), "menu-confirm", width: 360, dir: dir)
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
            // MOCK configuration previews. Never look up or store a real key.
            let original = m.settings
            m.settings.privacy.localOnly = false
            m.settings.roles.semantic = ModelRef(provider: "openai", model: "gpt-6.2-sol")
            shot(SettingsView(initial: .models), "models-light", width: 880, height: 640, dir: dir, light: true)
            shot(SettingsView(initial: .models), "models-dark", width: 780, height: 540, dir: dir)
            m.settings = original
            shot(SettingsView(initial: .voice), "18-settings-voice", width: 880, height: 640, dir: dir)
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

    /// Film source: one real rules-only run on the practice desktop (sample messages), recorded as
    /// frames of the command bar floating over the desktop it drives, plus transparent Lens marks.
    /// The harness plays the user's part — it types the instruction and clicks "Allow once" on the
    /// confirmation card through the same method the button calls. Nothing here runs outside
    /// --film, and the product never approves anything by itself.
    static func film(_ m: AppModel, dir: URL) async {
        let command = "Open Mail, click New Message, set To to dana@example.com and click Send"
        m.target = .sandbox
        m.mode = .copilot
        m.architectureOverride = .deterministic
        m.settings.safety.previewForms = false
        m.settings.privacy.keepHistory = false
        m.settings.voice.speakReplies = false
        m.resetSandbox()
        try? await Task.sleep(for: .milliseconds(400))

        for state in CompanionState.allCases {
            let r = ImageRenderer(content: Lens(state: state).environment(m).environment(\.theme, m.theme).frame(width: 512, height: 512))
            r.scale = 1
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("lens-\(state.rawValue).png"))
            }
        }

        let content = ZStack(alignment: .top) {
            FilmDesktop()
            CommandBarView().padding(.top, 96)
            // The agent's overlay sits above every window, the command bar included, as it does live.
            OverlayView(geometry: OverlayGeometry(origin: .zero, scale: 1), showEdgeGlow: false).frame(width: 1440, height: 900)
                .allowsHitTesting(false)
        }
        .environment(m).environment(\.theme, m.theme).frame(width: 1440, height: 900)
        let host = NSHostingView(rootView: content)
        host.frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = host

        struct Shot: Codable { var t: Double; var file: String; var steps: Int; var confirm: Bool; var done: Bool; var label: String? }
        var shots: [Shot] = []
        var marks: [String: Double] = [:]
        let writer = DispatchQueue(label: "film.writer")
        let px = (Int(ProcessInfo.processInfo.environment["FILM_W"] ?? "") ?? 2880, Int(ProcessInfo.processInfo.environment["FILM_H"] ?? "") ?? 1800)
        var captureCost = 0.0
        func capture(_ t: Double) {
            host.layoutSubtreeIfNeeded()
            let c0 = Date()
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px.0, pixelsHigh: px.1, bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: rep)
            captureCost += Date().timeIntervalSince(c0)
            let file = String(format: "f%05d.jpg", shots.count)
            let url = dir.appendingPathComponent(file)
            nonisolated(unsafe) let r = rep
            writer.async { try? r.representation(using: .jpeg, properties: [.compressionFactor: 0.92])?.write(to: url) }
            let actions = m.activity.filter { $0.kind == .action }
            shots.append(Shot(t: t, file: file, steps: actions.filter { $0.status == .ok }.count, confirm: m.confirmation != nil,
                              done: m.summary != nil && !m.isRunning, label: actions.last(where: { $0.status == .running })?.title))
            filmCaptured += 1
        }

        // Typing is not time-critical: capture it one step at a time on a 15 fps clock.
        var clock = 0.0
        for _ in 0..<8 { capture(clock); clock += 1.0 / 15 }
        marks["typingStarts"] = clock
        for n in stride(from: 0, through: command.count, by: 2) {
            m.input = String(command.prefix(n))
            try? await Task.sleep(for: .milliseconds(30))
            capture(clock); clock += 1.0 / 15
        }
        m.input = command
        try? await Task.sleep(for: .milliseconds(30))
        for _ in 0..<9 { capture(clock); clock += 1.0 / 15 }

        // The run itself, in real time (each step is held so every settled state is captured).
        marks["submitted"] = clock
        m.submit()
        let runStart = Date(), base = clock
        // Script the synthetic demonstration only. Give each prompt its own reading time.
        guard m.target == .sandbox, m.architectureOverride == .deterministic else { exit(2) }
        var approveAt: Date?
        var prompt = 0
        while Date().timeIntervalSince(runStart) < 60 {
            let t = base + Date().timeIntervalSince(runStart)
            if m.confirmation == nil {
                approveAt = nil
            } else if approveAt == nil {
                prompt += 1
                marks["confirmation-\(prompt)"] = t
                approveAt = Date().addingTimeInterval(2.4)
            } else if let a = approveAt, Date() >= a, m.target == .sandbox {
                marks["approved-\(prompt)"] = t
                approveAt = nil
                m.resolveConfirmation(true)
            }
            if !m.isRunning && marks["finished"] == nil { marks["finished"] = t }
            capture(t)
            if let f = marks["finished"], t - f > 3 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        writer.sync {}
        guard m.summary?.outcome == .completed else { print("Film run did not complete"); exit(1) }
        var concat = "ffconcat version 1.0\n"
        for (i, s) in shots.enumerated() {
            concat += "file '\(s.file)'\n"
            if i + 1 < shots.count { concat += "duration \(shots[i + 1].t - s.t)\n" }
        }
        concat += "file '\(shots.last?.file ?? "")'\n"
        try? concat.write(to: dir.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
        if let data = try? JSONEncoder().encode(shots) { try? data.write(to: dir.appendingPathComponent("shots.json")) }
        let summary: [String: Any] = [
            "command": command, "frames": shots.count, "seconds": shots.last?.t ?? 0, "marks": marks,
            "durationMs": m.summary?.durationMs ?? 0, "actions": m.summary?.actions ?? 0, "modelCalls": m.summary?.modelCalls ?? 0,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("film.json"))
        }
        print("Film source · \(shots.count) frames · \(String(format: "%.1f", shots.last?.t ?? 0)) s · capture \(String(format: "%.0f", captureCost / Double(max(1, shots.count)) * 1000)) ms/frame")
    }

    static func shot<V: View>(_ view: V, _ name: String, width: CGFloat, height: CGFloat? = nil, dir: URL, light: Bool = false) {
        let m = AppModel.shared
        let content = ZStack(alignment: .top) {
            Color(red: 0.36, green: 0.33, blue: 0.29)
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

/// MOCK target and label positions. A real AgentCursor at the edge of a synthetic field.
private struct CursorStudy: View {
    var body: some View {
        let target = CGRect(x: 306, y: 132, width: 294, height: 46)
        ZStack(alignment: .topLeading) {
            Depth.surface
            Text("New message").font(.display(22)).foregroundStyle(Depth.text).offset(x: 40, y: 38)
            Text("Recipient").font(.system(size: 16)).foregroundStyle(Depth.text2).offset(x: 40, y: 144)
            Text(verbatim: "dana@example.com").foregroundStyle(Depth.text).frame(width: 294, height: 46)
                .background(Depth.raised, in: RoundedRectangle(cornerRadius: 9))
                .position(x: target.midX, y: target.midY)
            TargetHighlight(rect: target.insetBy(dx: -4, dy: -4))
            AgentCursor(style: .comet, point: CGPoint(x: 573, y: 157), glideMs: 0,
                        intent: .init(kind: .type, verb: "Typing", object: "in Recipient", symbol: "keyboard"),
                        pulse: 0, target: target)
        }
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

/// The practice desktop alone at 1:1, with the agent overlay, for film capture.
private struct FilmDesktop: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ZStack(alignment: .topLeading) {
            if let img = model.sandboxImage {
                Image(decorative: img, scale: 1).resizable().interpolation(.high).frame(width: 1440, height: 900)
            } else {
                Color.black.frame(width: 1440, height: 900)
            }
        }
        .frame(width: 1440, height: 900)
    }
}

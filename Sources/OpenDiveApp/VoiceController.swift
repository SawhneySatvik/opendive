import SwiftUI
import Observation
import AVFoundation
import OpenDiveCore
import OpenDiveMac

/// Push-to-talk voice input: on-device streaming transcription, live waveform, barge-in.
/// Audio is processed in memory and never written to disk.
@MainActor @Observable
final class VoiceController {
    private(set) var listening = false
    private(set) var speaking = false
    private(set) var levels: [Double] = Array(repeating: 0, count: 36)
    private(set) var partial = ""
    var error: String?
    private(set) var firstPartialMs: Double?
    /// Speculative interpretation of a stable partial transcript (display only; never executed).
    private(set) var interpretation: [String] = []
    var liveInterpretation = true
    var bargeInEnabled = true

    var onFinal: ((String) -> Void)?
    var onStop: (() -> Void)?
    var isAgentRunning: (() -> Bool)?

    private var service: SpeechService?
    private var consumer: Task<Void, Never>?
    private var speculator = IntentSpeculator()
    private var gotFinal = false

    func start(localeID: String) async {
        guard !listening else { return }
        error = nil
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)  // triggered by the user's own key press / click
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            error = "Microphone access is off. Enable it in System Settings › Privacy & Security › Microphone."
            return
        }
        let svc = service?.locale.identifier == localeID ? service! : SpeechService(locale: Locale(identifier: localeID))
        service = svc
        do {
            let stream = try await svc.start()
            listening = true
            partial = ""
            interpretation = []
            gotFinal = false
            speculator = IntentSpeculator()
            consumer = Task { [weak self] in
                for await e in stream { self?.handle(e) }
            }
        } catch {
            self.error = "\(error)"
            listening = false
        }
    }

    /// Ends the utterance and delivers the final transcript.
    func finish() {
        guard listening else { return }
        let svc = service
        Task { await svc?.stop() }
    }

    /// Drops the utterance immediately (emergency stop).
    func cancel() {
        guard listening else { return }
        let svc = service
        gotFinal = true
        Task { await svc?.cancel() }
    }

    private func handle(_ e: VoiceEvent) {
        switch e {
        case .level(let l):
            levels.removeFirst()
            levels.append(l)
        case .speechStarted:
            speaking = true
        case .speechEnded:
            speaking = false
        case .partial(let t):
            partial = t
            firstPartialMs = service?.firstPartialMs
            switch speculator.ingest(partial: t) {
            case .stop where bargeInEnabled && isAgentRunning?() == true:
                // Barge-in: a stop word while the agent acts halts it immediately, before the utterance ends.
                onStop?()
                gotFinal = true
                cancel()
            case .speculate(let parsed) where liveInterpretation:
                interpretation = parsed.steps.map(IntentText.describe)
            default:
                break
            }
        case .final(let t):
            guard !gotFinal else { return }
            gotFinal = true
            if case .stop = speculator.ingest(final: t), isAgentRunning?() == true { onStop?() } else { onFinal?(t) }
            partial = ""
        case .error(let m):
            error = m
        case .stopped:
            listening = false
            speaking = false
            levels = Array(repeating: 0, count: levels.count)
            interpretation = []
            if !gotFinal, !partial.isEmpty { gotFinal = true; onFinal?(partial) }
            partial = ""
        }
    }
}

/// Live input waveform: mirrored rounded bars that breathe with the voice level.
struct Waveform: View {
    var levels: [Double]
    var active: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { i, l in
                Capsule()
                    .fill(theme.gradient)
                    .frame(width: 3, height: max(3, CGFloat(active ? l : 0) * 26 + (active ? 3 : 0)))
                    .opacity(active ? 0.55 + 0.45 * Double(i) / Double(max(1, levels.count)) : 0.25)
            }
        }
        .animation(theme.reduceMotion ? nil : .easeOut(duration: 0.08), value: levels)
        .frame(height: 30)
    }
}

enum IntentText {
    static func describe(_ s: IntentStep) -> String {
        switch s {
        case .openApp(let a): return "Open \(a)"
        case .activate(let t, let b, let n): return "\(b == .right ? "Right-click" : (n > 1 ? "Double-click" : "Click")) \(t)"
        case .typeText(let t, let into): return "Type “\(t)”\(into.map { " into \($0)" } ?? "")"
        case .setField(let f, let v): return "Set \(f) to “\(v)”"
        case .key(let k, _): return "Press \(HotkeyCenter.Hotkey(key: k.key, modifiers: k.modifiers))"
        case .scroll(let d, _, _): return "Scroll \(d)"
        case .toggle(let t, let on): return on == false ? "Turn off \(t)" : "Turn on \(t)"
        case .wait(let s): return "Wait \(s) s"
        case .drag(let a, let b): return "Drag \(a) to \(b)"
        case .stop: return "Stop"
        }
    }
}

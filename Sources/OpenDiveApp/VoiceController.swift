import SwiftUI
import Observation
import AVFoundation
import OpenDiveCore
import OpenDiveMac

/// Push-to-talk voice input: on-device streaming transcription, live waveform, barge-in. With Sarvam
/// chosen in Settings › Voice, push-to-talk clips are transcribed by Saaras and replies spoken by Bulbul.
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
    private var sessionID: UUID?
    private var timer: Task<Void, Never>?
    private var starting: Task<Void, Never>?
    private(set) var deadline: Date?
    private let synthesizer = AVSpeechSynthesizer()

    // Cloud voice (Sarvam). `makeSarvam` returns nil when there is no key or Local-only is on.
    var provider: VoiceProvider = .onDevice
    var sarvamLanguage = "unknown"
    var sarvamSpeaker = "shubh"
    var sarvamReplyLanguage = "en-IN"
    /// App and contact names that bias transcription toward words the user is likely to say.
    var keyterms: [String] = ["OpenDive", "Notes", "Mail", "Signup", "Files", "System Settings"]
    var makeSarvam: (() -> SarvamSpeech?)?
    /// Spending: `authorizeSpend` throws when a remote call would exceed a limit; `recordSpend` books its cost.
    var authorizeSpend: (() throws -> Void)?
    var recordSpend: ((Double) -> Void)?
    /// True while a recorded clip is with the cloud transcriber.
    private(set) var transcribing = false
    private(set) var lastLanguage: String?
    private var recorder: ClipRecorder?
    private var player: AVAudioPlayer?
    private var speechTask: Task<Void, Never>?

    var usesCloudVoice: Bool { provider == .sarvam }

    /// MOCK states for the offscreen view exporter. Never touches audio or provider clients.
    func previewSpeech(listening: Bool = false, transcribing: Bool = false) {
        guard CommandLine.arguments.contains(where: { $0.hasPrefix("--snapshot=") }) else { return }
        self.listening = listening
        self.transcribing = transcribing
        partial = listening ? "Open Mail and draft a message to Dana" : ""
    }

    func silence() {
        synthesizer.stopSpeaking(at: .immediate)
        speechTask?.cancel()
        speechTask = nil
        player?.stop()
        player = nil
    }

    func speak(_ text: String, locale: String) {
        guard !listening, !text.isEmpty, !SecretHeuristics.containsSecret(text) else { return }
        if provider == .sarvam, let sarvam = makeSarvam?() {
            silence()
            let utterance = String(text.prefix(280)), language = sarvamReplyLanguage, speaker = sarvamSpeaker
            speechTask = Task { [weak self] in
                do {
                    try Task.checkCancellation()
                    try self?.authorizeSpend?()
                    let wav = try await sarvam.synthesize(text: utterance, language: language, speaker: speaker)
                    self?.recordSpend?(SarvamSpeech.speechCostUSD(characters: utterance.count))
                    guard !Task.isCancelled, let self, !self.listening else { return }
                    self.player = try AVAudioPlayer(data: wav)
                    self.player?.play()
                } catch {
                    if !Task.isCancelled { self?.error = "Sarvam could not speak the reply: \(error)" }
                }
            }
            return
        }
        guard let voice = AVSpeechSynthesisVoice(language: locale) else { return }
        silence()
        let utterance = AVSpeechUtterance(string: String(text.prefix(280)))
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    func begin(localeID: String, handsFreeSeconds: Int? = nil) {
        guard !listening, starting == nil else { return }
        if transcribing { cancel() }
        starting = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.starting = nil
            await self.start(localeID: localeID, handsFreeSeconds: handsFreeSeconds)
        }
    }

    private func start(localeID: String, handsFreeSeconds: Int?) async {
        guard !listening else { return }
        silence()
        let id = UUID()
        sessionID = id
        listening = true
        partial = ""
        error = nil
        gotFinal = false
        interpretation = []
        firstPartialMs = nil
        speculator = IntentSpeculator()
        if let seconds = handsFreeSeconds {
            let limit = max(15, min(600, seconds))
            deadline = Date().addingTimeInterval(Double(limit))
            timer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(limit)) } catch { return }
                if self?.sessionID == id { self?.cancel() }
            }
        }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        }
        guard sessionID == id else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            error = "Microphone access is off. Enable it in System Settings › Privacy & Security › Microphone."
            cancel()
            return
        }
        if provider == .sarvam && handsFreeSeconds == nil {
            startClip(id)
            return
        }
        let svc = SpeechService(locale: Locale(identifier: localeID))
        service = svc
        do {
            let stream = try await svc.start()
            guard sessionID == id else { await svc.cancel(); return }
            consumer = Task { [weak self] in
                for await event in stream {
                    guard let self, self.sessionID == id, !Task.isCancelled else { return }
                    if let end = self.deadline, Date() >= end { self.cancel(); return }
                    self.handle(event)
                }
            }
        } catch {
            guard sessionID == id else { return }
            self.error = "\(error)"
            cancel()
        }
    }

    /// Push-to-talk with a cloud transcriber: record a clip in memory, send it when the key is released.
    private func startClip(_ id: UUID) {
        guard makeSarvam?() != nil else {
            error = "Sarvam voice needs a Sarvam key in Settings › Models and Local-only turned off."
            cancel()
            return
        }
        let rec = ClipRecorder()
        do {
            let stream = try rec.start()
            recorder = rec
            consumer = Task { [weak self] in
                for await event in stream {
                    guard let self, self.sessionID == id, !Task.isCancelled else { return }
                    // The recorder stops itself at the clip limit; send what it has.
                    if case .stopped = event { self.finishClip(); return }
                    self.handle(event)
                }
            }
        } catch {
            self.error = "\(error)"
            cancel()
        }
    }

    private func finishClip() {
        guard let rec = recorder, let id = sessionID else { return }
        recorder = nil
        consumer?.cancel()
        consumer = nil
        let wav = rec.stop()
        listening = false
        speaking = false
        levels = Array(repeating: 0, count: levels.count)
        guard let wav, let sarvam = makeSarvam?() else { cancel(); return }
        transcribing = true
        let language = sarvamLanguage, terms = keyterms
        consumer = Task { [weak self] in
            do {
                guard !Task.isCancelled, self?.sessionID == id else { return }
                try self?.authorizeSpend?()
                let t = try await sarvam.transcribe(wav: wav, language: language, keyterms: terms)
                self?.recordSpend?(SarvamSpeech.transcriptionCostUSD(seconds: WAV.duration(wav) ?? 0))
                guard !Task.isCancelled, let self, self.sessionID == id else { return }
                self.transcribing = false
                self.sessionID = nil
                self.lastLanguage = t.languageCode
                guard !t.text.isEmpty else { self.error = "Sarvam didn't hear any words. Try again a little closer to the microphone."; return }
                if case .stop = self.speculator.ingest(final: t.text) { self.onStop?() } else { self.onFinal?(t.text) }
            } catch {
                guard let self, self.sessionID == id else { return }
                self.transcribing = false
                self.sessionID = nil
                self.error = "Sarvam transcription failed: \(error)"
            }
        }
    }

    func finish() {
        if starting != nil { cancel(); return }
        if recorder != nil { finishClip(); return }
        guard listening else { return }
        guard deadline == nil, consumer != nil else { cancel(); return }
        let svc = service
        Task { await svc?.stop() }
    }

    func cancel() {
        silence()
        starting?.cancel()
        starting = nil
        sessionID = nil
        timer?.cancel()
        timer = nil
        deadline = nil
        consumer?.cancel()
        consumer = nil
        let svc = service
        service = nil
        recorder?.cancel()
        recorder = nil
        transcribing = false
        listening = false
        speaking = false
        partial = ""
        levels = Array(repeating: 0, count: levels.count)
        interpretation = []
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
            case .stop where bargeInEnabled && (isAgentRunning?() == true || deadline != nil):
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
            guard !gotFinal || deadline != nil else { return }
            gotFinal = true
            partial = ""
            interpretation = []
            if case .stop = speculator.ingest(final: t) { onStop?() } else { onFinal?(t) }
        case .error(let m):
            error = m
            cancel()
        case .stopped:
            // Never promote an unstable partial transcript to an executable command.
            cancel()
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
    static func review(_ instruction: String) -> [String]? {
        if let edits = IntentParser.verifiedEditPreview(instruction) { return edits }
        let parsed = IntentParser.parse(instruction)
        guard parsed.confidence == 1, !parsed.steps.contains(.stop) else { return nil }
        return parsed.steps.map(describe)
    }

    static func describe(_ s: IntentStep) -> String {
        switch s {
        case .openApp(let a): return "Open \(a)"
        case .activate(let t, let b, let n): return "\(b == .right ? "Right-click" : (n > 1 ? "Double-click" : "Click")) \(t)"
        case .typeText(let t, let into): return "Type “\(t)”\(into.map { " into \($0)" } ?? "")"
        case .setField(let f, let v): return "Set \(f) to “\(v)”"
        case .key(let k, let n): return "Press \(HotkeyCenter.Hotkey(key: k.key, modifiers: k.modifiers)) ×\(n)"
        case .scroll(let d, let n, let t): return "Scroll \(d) \(n) \(t ?? "")"
        case .toggle(let t, let on): return on.map { $0 ? "Turn on \(t)" : "Turn off \(t)" } ?? "Toggle \(t)"
        case .wait(let s): return "Wait \(s) s"
        case .drag(let a, let b): return "Drag \(a) to \(b)"
        case .stop: return "Stop"
        }
    }
}

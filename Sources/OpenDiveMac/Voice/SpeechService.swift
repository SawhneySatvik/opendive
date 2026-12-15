import Foundation
import AVFoundation
import Speech
import OpenDiveCore

public enum VoiceEvent: Sendable, Hashable {
    /// Normalized input level 0…1 (for the waveform), ~30 per second.
    case level(Double)
    case speechStarted
    case speechEnded
    case partial(String)
    case final(String)
    case error(String)
    case stopped
}

/// Single-shot flag for the converter input block (called synchronously by `convert`).
final class OnceFlag: @unchecked Sendable { var fired = false }

/// Energy-based voice-activity detection with hysteresis and an adaptive noise floor.
public struct VoiceActivityDetector: Sendable {
    public var noiseFloor: Double = 0.01
    public var onRatio: Double = 3.0
    public var offRatio: Double = 1.8
    public var hangoverMs: Double = 450
    public private(set) var speaking = false
    private var lastVoiceNs: UInt64 = 0

    public init() {}

    /// Returns `.speechStarted` / `.speechEnded` on transitions.
    public mutating func ingest(rms: Double, atNs now: UInt64) -> VoiceEvent? {
        if !speaking { noiseFloor = 0.95 * noiseFloor + 0.05 * min(rms, noiseFloor * 2) }
        if rms > noiseFloor * onRatio {
            lastVoiceNs = now
            if !speaking { speaking = true; return .speechStarted }
        } else if speaking, rms < noiseFloor * offRatio, now.msSince(lastVoiceNs) > hangoverMs {
            speaking = false
            return .speechEnded
        }
        return nil
    }
}

/// On-device streaming transcription with SpeechAnalyzer/SpeechTranscriber (macOS 26).
/// Audio buffers go from the microphone straight into the analyzer and are never stored.
public final class SpeechService: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var continuation: AsyncStream<VoiceEvent>.Continuation?
    private var vad = VoiceActivityDetector()
    private let clock = SystemMonotonicClock()
    public let locale: Locale
    /// Partial-result latency: speech onset → first partial (ms).
    public private(set) var firstPartialMs: Double?
    private var speechStartNs: UInt64?

    public init(locale: Locale = Locale(identifier: "en-US")) { self.locale = locale }

    public static var isAvailable: Bool { SpeechTranscriber.isAvailable }

    /// Whether the transcription model for `locale` is installed (downloads are never automatic).
    public static func isInstalled(_ locale: Locale) async -> Bool {
        let installed = await SpeechTranscriber.installedLocales
        return installed.contains { $0.identifier(.bcp47) == locale.identifier(.bcp47) }
    }

    public var isRunning: Bool { lock.withLock { engine != nil } }

    /// Starts listening. Requires Microphone (and Speech Recognition) permission.
    public func start() async throws -> AsyncStream<VoiceEvent> {
        await stop()
        guard Self.isAvailable else { throw PlatformError("on-device speech transcription is not available on this Mac") }
        guard await Self.isInstalled(locale) else {
            throw PlatformError("the speech model for \(locale.identifier) is not installed; install it from Settings › Voice")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                                            attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw PlatformError("no compatible audio format for speech analysis")
        }
        let (events, eventCont) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let (inputs, inputCont) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingNewest(64))
        try await analyzer.start(inputSequence: inputs)

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)
        guard let converter = AVAudioConverter(from: hwFormat, to: format) else { throw PlatformError("cannot convert microphone audio") }
        input.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
            guard let self else { return }
            // Level + VAD on the raw buffer.
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += ch[i] * ch[i] }
                let rms = n > 0 ? Double(sqrt(sum / Float(n))) : 0
                let now = self.clock.nowNs()
                eventCont.yield(.level(min(1, rms * 12)))
                if let e = self.lock.withLock({ self.vad.ingest(rms: rms, atNs: now) }) {
                    if e == .speechStarted { self.lock.withLock { self.speechStartNs = now; self.firstPartialMs = nil } }
                    eventCont.yield(e)
                }
            }
            // Convert to the analyzer format and feed it (in memory only).
            let ratio = format.sampleRate / hwFormat.sampleRate
            let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
            guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: cap) else { return }
            let fed = OnceFlag()
            nonisolated(unsafe) let source = buffer  // consumed synchronously inside convert()
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                if fed.fired { status.pointee = .noDataNow; return nil }
                fed.fired = true
                status.pointee = .haveData
                return source
            }
            if err == nil, out.frameLength > 0 { inputCont.yield(AnalyzerInput(buffer: out)) }
        }
        engine.prepare()
        try engine.start()

        let task = Task { [weak self] in
            do {
                for try await r in transcriber.results {
                    let text = String(r.text.characters)
                    if r.isFinal { eventCont.yield(.final(text)) } else {
                        if let self, self.lock.withLock({ self.firstPartialMs == nil }), let s = self.lock.withLock({ self.speechStartNs }) {
                            let ms = self.clock.nowNs().msSince(s)
                            self.lock.withLock { self.firstPartialMs = ms }
                        }
                        eventCont.yield(.partial(text))
                    }
                }
            } catch {
                eventCont.yield(.error("\(error)"))
            }
        }
        lock.withLock {
            self.engine = engine
            self.analyzer = analyzer
            self.inputContinuation = inputCont
            self.resultsTask = task
            self.continuation = eventCont
            self.vad = VoiceActivityDetector()
        }
        return events
    }

    /// Stops listening and flushes the final transcript.
    public func stop() async {
        let (engine, analyzer, input, task, cont) = lock.withLock {
            defer { self.engine = nil; self.analyzer = nil; self.inputContinuation = nil; self.resultsTask = nil; self.continuation = nil }
            return (self.engine, self.analyzer, self.inputContinuation, self.resultsTask, self.continuation)
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        input?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        _ = await task?.value
        cont?.yield(.stopped)
        cont?.finish()
    }

    /// Immediate cancel (barge-in / emergency stop): drops pending audio without finalizing.
    public func cancel() async {
        let (engine, analyzer, input, task, cont) = lock.withLock {
            defer { self.engine = nil; self.analyzer = nil; self.inputContinuation = nil; self.resultsTask = nil; self.continuation = nil }
            return (self.engine, self.analyzer, self.inputContinuation, self.resultsTask, self.continuation)
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        input?.finish()
        await analyzer?.cancelAndFinishNow()
        task?.cancel()
        cont?.yield(.stopped)
        cont?.finish()
    }
}

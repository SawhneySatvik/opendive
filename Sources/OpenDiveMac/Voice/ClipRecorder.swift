import Foundation
import AVFoundation
import OpenDiveCore

/// Records one push-to-talk clip from the microphone as 16 kHz mono PCM, in memory only, for a cloud
/// transcriber. Emits the same level and voice-activity events as `SpeechService` so the waveform works
/// unchanged. Recording stops on its own at `SarvamSpeech.maxClipSeconds`; nothing touches the disk.
public final class ClipRecorder: @unchecked Sendable {
    // @unchecked: every mutable field below is read and written only while holding `lock`
    // (AVAudioEngine is not Sendable, so a Mutex-held struct cannot carry it).
    private struct State {
        var engine: AVAudioEngine?
        var samples: [Int16] = []
        var continuation: AsyncStream<VoiceEvent>.Continuation?
        var vad = VoiceActivityDetector()
        var limitHit = false
    }
    private let lock = NSLock()
    private var s = State()
    private let clock = SystemMonotonicClock()
    public static let sampleRate = 16_000

    public init() {}

    /// Starts recording. Requires Microphone permission, which the caller must already hold.
    public func start() throws -> AsyncStream<VoiceEvent> {
        cancel()
        let (events, cont) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hw = input.outputFormat(forBus: 0)
        guard let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Self.sampleRate), channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: hw, to: target) else { throw PlatformError("cannot convert microphone audio") }
        let limit = Int(SarvamSpeech.maxClipSeconds * Double(Self.sampleRate))
        input.installTap(onBus: 0, bufferSize: 1024, format: hw) { [weak self] buffer, _ in
            guard let self else { return }
            if let ch = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += ch[i] * ch[i] }
                let rms = n > 0 ? Double(sqrt(sum / Float(n))) : 0
                cont.yield(.level(min(1, rms * 12)))
                let now = self.clock.nowNs()
                if let e = self.lock.withLock({ self.s.vad.ingest(rms: rms, atNs: now) }) { cont.yield(e) }
            }
            let cap = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / hw.sampleRate + 32)
            guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
            let fed = OnceFlag()
            nonisolated(unsafe) let source = buffer  // consumed synchronously inside convert()
            var err: NSError?
            converter.convert(to: out, error: &err) { _, status in
                if fed.fired { status.pointee = .noDataNow; return nil }
                fed.fired = true
                status.pointee = .haveData
                return source
            }
            guard err == nil, out.frameLength > 0, let p = out.int16ChannelData?[0] else { return }
            let chunk = Array(UnsafeBufferPointer(start: p, count: Int(out.frameLength)))
            let reachedLimit = self.lock.withLock { () -> Bool in
                guard !self.s.limitHit else { return false }
                self.s.samples.append(contentsOf: chunk.prefix(max(0, limit - self.s.samples.count)))
                if self.s.samples.count >= limit { self.s.limitHit = true; return true }
                return false
            }
            if reachedLimit { cont.yield(.stopped) }
        }
        engine.prepare()
        try engine.start()
        lock.withLock {
            s = State(engine: engine, samples: [], continuation: cont, vad: VoiceActivityDetector(), limitHit: false)
            s.samples.reserveCapacity(Self.sampleRate * 8)
        }
        return events
    }

    /// Stops recording and returns the clip as WAV bytes (nil when nothing was captured).
    public func stop() -> Data? {
        let (engine, samples, cont) = lock.withLock { () -> (AVAudioEngine?, [Int16], AsyncStream<VoiceEvent>.Continuation?) in
            defer { s = State() }
            return (s.engine, s.samples, s.continuation)
        }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        cont?.finish()
        // Less than a quarter second is a tap of the key, not speech.
        guard samples.count >= Self.sampleRate / 4 else { return nil }
        return WAV.pcm16(samples, sampleRate: Self.sampleRate)
    }

    /// Drops the clip without returning it.
    public func cancel() { _ = stop() }
}

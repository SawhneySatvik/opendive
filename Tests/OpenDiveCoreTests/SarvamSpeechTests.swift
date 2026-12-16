import Foundation
import Testing
@testable import OpenDiveCore

/// MOCK: every test replays canned Sarvam responses through `ReplayTransport`; no network, no key.
@Suite struct SarvamSpeechTests {
    @Test func switchingProvidersOrRevokingCloudAccessStopsPendingVoice() {
        var cloud = OpenDiveSettings()
        cloud.privacy.localOnly = false
        cloud.voice.provider = .sarvam
        var updated = cloud
        updated.voice.sarvamLanguage = "hi-IN"
        #expect(!updated.cancelsVoiceSession(comparedTo: cloud))
        updated.privacy.localOnly = true
        #expect(updated.cancelsVoiceSession(comparedTo: cloud))
        updated = cloud
        updated.voice.provider = .onDevice
        #expect(updated.cancelsVoiceSession(comparedTo: cloud))
        #expect(cloud.cancelsVoiceSession(comparedTo: updated))
    }

    @Test func transcriptionRequestIsMultipartWithKeyHeader() throws {
        let s = SarvamSpeech(apiKey: "test-key", transport: ReplayTransport([]))
        let wav = WAV.pcm16([0, 100, -100, 0], sampleRate: 16_000)
        let r = s.transcriptionRequest(wav: wav, language: nil, keyterms: ["OpenDive"], boundary: "B")
        #expect(r.url?.absoluteString == "https://api.sarvam.ai/speech-to-text")
        #expect(r.value(forHTTPHeaderField: "api-subscription-key") == "test-key")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        let body = String(decoding: try #require(r.httpBody), as: UTF8.self)
        #expect(body.contains("name=\"model\"\r\n\r\nsaaras:v4"))
        #expect(body.contains("name=\"language_code\"\r\n\r\nunknown"))
        #expect(body.contains("filename=\"speech.wav\""))
        #expect(body.hasSuffix("--B--\r\n"))
    }

    @Test func transcribeParsesTranscriptAndLanguage() async throws {
        let t = ReplayTransport([.init(body: #"{"request_id":"r1","transcript":"  Open Notes ","language_code":"hi-IN"}"#)])
        let s = SarvamSpeech(apiKey: "k", transport: t)
        let out = try await s.transcribe(wav: WAV.pcm16(Array(repeating: 0, count: 8000), sampleRate: 16_000))
        #expect(out.text == "Open Notes")
        #expect(out.languageCode == "hi-IN")
    }

    @Test func speechRequestClampsAndFallsBackToEnglish() throws {
        let s = SarvamSpeech(apiKey: "k", transport: ReplayTransport([]))
        let r = try s.speechRequest(text: String(repeating: "a", count: 3000), language: "xx-YY", speaker: "Shubh", pace: 9)
        let data = try #require(r.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((body["text"] as? String)?.count == SarvamSpeech.maxSpeechCharacters)
        #expect(body["language_code"] as? String == "en-IN")
        #expect(body["speaker"] as? String == "shubh")
        #expect(body["pace"] as? Double == 2)
        #expect(body["model"] as? String == "bulbul:v3")
    }

    @Test func synthesizeDecodesBase64Audio() async throws {
        let wav = WAV.pcm16([1, 2, 3], sampleRate: 22_050)
        let t = ReplayTransport([.init(body: #"{"request_id":"r","audios":["\#(wav.base64EncodedString())"]}"#)])
        let audio = try await SarvamSpeech(apiKey: "k", transport: t).synthesize(text: "Done")
        #expect(audio == wav)
    }

    @Test func httpErrorsSurfaceTheMessage() async {
        let t = ReplayTransport([.init(status: 402, body: #"{"error":{"message":"quota exhausted"}}"#)])
        await #expect(throws: ProviderError.self) { _ = try await SarvamSpeech(apiKey: "k", transport: t).synthesize(text: "hi") }
    }

    @Test func missingKeyNeverSendsARequest() async {
        let t = ReplayTransport([])
        await #expect(throws: ProviderError.self) { _ = try await SarvamSpeech(apiKey: "", transport: t).synthesize(text: "hi") }
        #expect(t.requests.isEmpty)
    }

    @Test func wavHeaderAndDuration() {
        let wav = WAV.pcm16(Array(repeating: 0, count: 16_000), sampleRate: 16_000)
        #expect(wav.count == 44 + 32_000)
        #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
        #expect(WAV.duration(wav) == 1.0)
    }
}

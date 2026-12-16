import Foundation

/// Sarvam AI speech over REST: Saaras transcription (speech to text) and Bulbul synthesis (text to speech).
///
/// Audio travels in the request body straight from memory; nothing is written to disk. The caller decides
/// whether a cloud voice may be used at all (opt-in in Settings › Voice, refused under Local-only).
/// Reference: docs.sarvam.ai `POST /speech-to-text` (multipart) and `POST /text-to-speech` (JSON).
public struct SarvamSpeech: Sendable {
    public static let defaultBaseURL = URL(string: "https://api.sarvam.ai")!
    /// The REST endpoint is meant for clips under 30 seconds; longer audio needs Sarvam's batch API.
    public static let maxClipSeconds = 29.0
    /// Bulbul accepts at most 2,500 characters per request.
    public static let maxSpeechCharacters = 2_500

    public var apiKey: String
    public var baseURL: URL
    public var transport: any HTTPTransport
    public var transcriptionModel: String
    public var speechModel: String

    public init(apiKey: String, baseURL: URL = SarvamSpeech.defaultBaseURL, transport: any HTTPTransport = URLSessionTransport(timeout: 30),
                transcriptionModel: String = "saaras:v4", speechModel: String = "bulbul:v3") {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.transport = transport
        self.transcriptionModel = transcriptionModel
        self.speechModel = speechModel
    }

    public struct Transcript: Sendable, Hashable {
        public var text: String
        /// BCP-47 code Sarvam detected or was given (for example `hi-IN`), when it reports one.
        public var languageCode: String?
        public var requestID: String?
    }

    // MARK: Speech to text

    /// Builds the multipart request. `language` nil or "unknown" lets Sarvam detect the language.
    public func transcriptionRequest(wav: Data, language: String?, keyterms: [String] = [], boundary: String = "opendive-\(UUID().uuidString)") -> URLRequest {
        var req = URLRequest(url: baseURL.appendingPathComponent("speech-to-text"))
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "api-subscription-key")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", transcriptionModel)
        field("mode", "transcribe")
        field("language_code", language.flatMap { $0.isEmpty ? nil : $0 } ?? "unknown")
        let terms = keyterms.prefix(50).map { String($0.prefix(64)) }.filter { !$0.isEmpty }
        if !terms.isEmpty, let json = try? JSONSerialization.data(withJSONObject: Array(terms)), let s = String(data: json, encoding: .utf8) {
            field("keyterms", s)
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        req.httpBody = body
        return req
    }

    public func transcribe(wav: Data, language: String? = nil, keyterms: [String] = []) async throws -> Transcript {
        guard !apiKey.isEmpty else { throw ProviderError.missingCredentials("sarvam") }
        let (data, resp, _) = try await transport.send(transcriptionRequest(wav: wav, language: language, keyterms: keyterms))
        try Self.check(resp, data)
        return try Self.parseTranscript(data)
    }

    public static func parseTranscript(_ data: Data) throws -> Transcript {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.invalidResponse("Sarvam transcription: not a JSON object")
        }
        guard let text = obj["transcript"] as? String else { throw ProviderError.invalidResponse("Sarvam transcription: no transcript") }
        return Transcript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), languageCode: obj["language_code"] as? String,
                          requestID: obj["request_id"] as? String)
    }

    // MARK: Text to speech

    public func speechRequest(text: String, language: String, speaker: String, pace: Double = 1.0, sampleRate: Int = 22_050) throws -> URLRequest {
        let clipped = String(text.prefix(Self.maxSpeechCharacters))
        guard !clipped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ProviderError.invalidResponse("nothing to speak") }
        var req = URLRequest(url: baseURL.appendingPathComponent("text-to-speech"))
        req.httpMethod = "POST"
        req.setValue(apiKey, forHTTPHeaderField: "api-subscription-key")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "text": clipped, "language_code": Self.speechLanguages.contains(language) ? language : "en-IN",
            "speaker": speaker.lowercased(), "model": speechModel, "pace": min(2, max(0.5, pace)),
            "speech_sample_rate": sampleRate, "output_audio_codec": "wav",
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return req
    }

    /// Returns WAV bytes ready for in-memory playback.
    public func synthesize(text: String, language: String = "en-IN", speaker: String = "shubh", pace: Double = 1.0) async throws -> Data {
        guard !apiKey.isEmpty else { throw ProviderError.missingCredentials("sarvam") }
        let (data, resp, _) = try await transport.send(speechRequest(text: text, language: language, speaker: speaker, pace: pace))
        try Self.check(resp, data)
        return try Self.parseAudio(data)
    }

    public static func parseAudio(_ data: Data) throws -> Data {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any], let parts = obj["audios"] as? [String], !parts.isEmpty else {
            throw ProviderError.invalidResponse("Sarvam speech: no audio")
        }
        // Each part is a complete base64 file; the documented SDK joins the strings before decoding.
        guard let audio = Data(base64Encoded: parts.joined(), options: .ignoreUnknownCharacters), !audio.isEmpty else {
            throw ProviderError.invalidResponse("Sarvam speech: audio is not base64")
        }
        return audio
    }

    // MARK: Shared

    static func check(_ resp: HTTPURLResponse, _ data: Data) throws {
        guard (200..<300).contains(resp.statusCode) else {
            var message = String(decoding: data.prefix(600), as: UTF8.self)
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = obj["error"] as? [String: Any], let m = err["message"] as? String { message = m }
            throw ProviderError.http(status: resp.statusCode, body: message)
        }
    }

    /// Approximate USD cost (Sarvam bills in INR: ₹0.49 per minute of audio, ₹3 per 1,000 characters for Bulbul v3).
    public static func transcriptionCostUSD(seconds: Double) -> Double { seconds / 60 * 0.49 / 85 }
    public static func speechCostUSD(characters: Int) -> Double { Double(characters) / 1000 * 3.0 / 85 }

    /// Languages Saaras can transcribe ("unknown" detects automatically).
    public static let transcriptionLanguages: [(code: String, name: String)] = [
        ("unknown", "Detect automatically"), ("en-IN", "English"), ("hi-IN", "Hindi"), ("bn-IN", "Bengali"), ("gu-IN", "Gujarati"),
        ("kn-IN", "Kannada"), ("ml-IN", "Malayalam"), ("mr-IN", "Marathi"), ("od-IN", "Odia"), ("pa-IN", "Punjabi"),
        ("ta-IN", "Tamil"), ("te-IN", "Telugu"), ("as-IN", "Assamese"), ("ur-IN", "Urdu"), ("ne-IN", "Nepali"),
        ("kok-IN", "Konkani"), ("ks-IN", "Kashmiri"), ("sd-IN", "Sindhi"), ("sa-IN", "Sanskrit"), ("sat-IN", "Santali"),
        ("mni-IN", "Manipuri"), ("brx-IN", "Bodo"), ("mai-IN", "Maithili"), ("doi-IN", "Dogri"),
    ]
    /// Languages Bulbul can speak.
    public static let speechLanguages: Set<String> = ["bn-IN", "en-IN", "gu-IN", "hi-IN", "kn-IN", "ml-IN", "mr-IN", "od-IN", "pa-IN", "ta-IN", "te-IN"]
    /// Bulbul v3 voices (lowercase, as the API expects).
    public static let speakers = ["shubh", "aditya", "ritu", "priya", "neha", "rahul", "pooja", "rohan", "simran", "kavya", "amit", "dev",
                                  "ishita", "shreya", "ratan", "varun", "manan", "sumit", "roopa", "kabir", "aayan", "ashutosh", "advait",
                                  "anand", "tanya", "tarun", "sunny", "mani", "gokul", "vijay", "shruti", "suhani", "mohit", "kavitha",
                                  "rehan", "soham", "rupali"]
}

/// Minimal RIFF/WAVE encoding for 16-bit mono PCM, used to hand a microphone clip to a speech API from memory.
public enum WAV {
    public static func pcm16(_ samples: [Int16], sampleRate: Int) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let dataBytes = UInt32(samples.count * 2)
        d.append(Data("RIFF".utf8)); u32(36 + dataBytes); d.append(Data("WAVE".utf8))
        d.append(Data("fmt ".utf8)); u32(16); u16(1); u16(1); u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2)); u16(2); u16(16)
        d.append(Data("data".utf8)); u32(dataBytes)
        samples.withUnsafeBufferPointer { buf in
            for s in buf { withUnsafeBytes(of: s.littleEndian) { d.append(contentsOf: $0) } }
        }
        return d
    }

    /// Duration in seconds of a PCM WAV produced by `pcm16`, or nil for anything else.
    public static func duration(_ wav: Data) -> Double? {
        guard wav.count >= 44, String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF" else { return nil }
        let rate = wav.subdata(in: 24..<28).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        let bytes = wav.subdata(in: 40..<44).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        return rate > 0 ? Double(bytes) / Double(rate * 2) : nil
    }
}

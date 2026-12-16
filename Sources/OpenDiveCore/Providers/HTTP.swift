import Foundation

public struct HTTPTiming: Sendable, Hashable {
    public var firstByteMs: Double?
    public var totalMs: Double
}

/// Injectable HTTP layer. Production uses one long-lived `URLSession` per provider (connection
/// reuse / HTTP/2); tests replay documented wire fixtures.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse, HTTPTiming)
    /// Streams response lines (for Server-Sent Events).
    func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

// A redirect must never forward a prompt, screenshot or credential to another endpoint.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public final class URLSessionTransport: HTTPTransport {
    let session: URLSession
    let clock = SystemMonotonicClock()

    public init(timeout: TimeInterval = 120) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout * 3
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg, delegate: NoRedirects(), delegateQueue: nil)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse, HTTPTiming) {
        let t0 = clock.nowNs()
        let (data, resp) = try await session.data(for: request)
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.invalidResponse("non-HTTP response") }
        return (data, http, HTTPTiming(firstByteMs: nil, totalMs: clock.nowNs().msSince(t0)))
    }

    public func lines(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (bytes, resp) = try await session.bytes(for: request)
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.invalidResponse("non-HTTP response") }
        let stream = AsyncThrowingStream<String, Error> { cont in
            let task = Task {
                do {
                    for try await line in bytes.lines { cont.yield(line) }
                    cont.finish()
                } catch { cont.finish(throwing: error) }
            }
            cont.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }

    /// Opens the TLS connection ahead of the first real request (research knob: pre-warming).
    public func prewarm(_ url: URL) async {
        var r = URLRequest(url: url)
        r.httpMethod = "HEAD"
        _ = try? await session.data(for: r)
    }
}

/// Minimal Server-Sent Events decoder.
public struct SSEEvent: Sendable, Hashable {
    public var event: String?
    public var data: String
}

public struct SSEDecoder: Sendable {
    private var event: String?
    private var data: [String] = []

    public init() {}

    /// Feed one line; returns a complete event on a blank line.
    public mutating func feed(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer { event = nil; data = [] }
            guard !data.isEmpty || event != nil else { return nil }
            return SSEEvent(event: event, data: data.joined(separator: "\n"))
        }
        if line.hasPrefix(":") { return nil }
        let (field, value): (Substring, Substring)
        if let i = line.firstIndex(of: ":") {
            field = line[..<i]
            var v = line[line.index(after: i)...]
            if v.first == " " { v = v.dropFirst() }
            value = v
        } else {
            field = Substring(line); value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        default: break
        }
        return nil
    }

    /// `bytes.lines` drops blank lines, so callers also flush when a new `event:` begins.
    public mutating func flush() -> SSEEvent? {
        guard !data.isEmpty else { return nil }
        defer { event = nil; data = [] }
        return SSEEvent(event: event, data: data.joined(separator: "\n"))
    }

    /// Feeds a line from a source that omits blank separator lines (URLSession `AsyncLineSequence`).
    public mutating func feedCompact(_ line: String) -> [SSEEvent] {
        var out: [SSEEvent] = []
        if line.hasPrefix("event:"), let e = flush() { out.append(e) }
        if line.isEmpty { if let e = flush() { out.append(e) }; return out }
        _ = feed(line)
        // A data line completes an event when the server sends single-line data (Anthropic, OpenAI do).
        if line.hasPrefix("data:"), let e = flush() { out.append(e) }
        return out
    }
}

enum HTTPSupport {
    static func jsonRequest(url: URL, headers: [String: String], body: JSONValue, timeout: TimeInterval = 120) throws -> URLRequest {
        var r = URLRequest(url: url, timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        r.httpBody = try body.serialized(sortedKeys: false)
        return r
    }

    /// Sends a request, retrying rate-limited and overloaded responses (429, 502, 503). Waits for the
    /// server's `Retry-After` seconds when given, otherwise 2, 4, 8 s, never longer than `maxWaitSeconds`.
    /// Cancellation (a stop) ends the wait immediately because `sleep` throws.
    static func sendRetrying(_ transport: any HTTPTransport, _ request: URLRequest, attempts: Int, maxWaitSeconds: Double,
                             sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) })
        async throws -> (Data, HTTPURLResponse, HTTPTiming) {
        var attempt = 1
        var backoff = 2.0
        while true {
            let (data, resp, timing) = try await transport.send(request)
            guard [429, 502, 503].contains(resp.statusCode), attempt < attempts else { return (data, resp, timing) }
            let hinted = resp.value(forHTTPHeaderField: "retry-after").flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            try await sleep(min(maxWaitSeconds, max(0, hinted ?? backoff)))
            backoff *= 2
            attempt += 1
        }
    }

    static func ensureOK(_ resp: HTTPURLResponse, _ data: Data) throws {
        guard (200..<300).contains(resp.statusCode) else {
            throw ProviderError.http(status: resp.statusCode, body: String(data: data, encoding: .utf8) ?? "")
        }
    }
}

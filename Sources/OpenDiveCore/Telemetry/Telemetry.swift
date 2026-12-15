import Foundation
import SQLite3
import os

// MARK: - Statistics

public struct LatencySummary: Codable, Sendable, Hashable {
    public var count: Int
    public var mean: Double
    public var min: Double
    public var p50: Double
    public var p90: Double
    public var p95: Double
    public var p99: Double
    public var max: Double

    public init(_ samples: [Double]) {
        let s = samples.filter { $0.isFinite }.sorted()
        count = s.count
        guard !s.isEmpty else { mean = 0; min = 0; p50 = 0; p90 = 0; p95 = 0; p99 = 0; max = 0; return }
        mean = s.reduce(0, +) / Double(s.count)
        min = s.first!
        max = s.last!
        p50 = Self.percentile(s, 0.50)
        p90 = Self.percentile(s, 0.90)
        p95 = Self.percentile(s, 0.95)
        p99 = Self.percentile(s, 0.99)
    }

    /// Linear interpolation between closest ranks (type 7). `sorted` must be ascending.
    public static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let h = Double(sorted.count - 1) * q
        let lo = Int(h.rounded(.down)), hi = Swift.min(lo + 1, sorted.count - 1)
        return sorted[lo] + (h - Double(lo)) * (sorted[hi] - sorted[lo])
    }

    public func formatted(_ unit: String = "ms", digits: Int = 1) -> String {
        let f = "%.\(digits)f"
        return "p50 \(String(format: f, p50))\(unit) · p95 \(String(format: f, p95))\(unit) · max \(String(format: f, max))\(unit) (n=\(count))"
    }
}

/// os_signpost intervals for Instruments (zero cost when not recording).
public enum Signposts {
    public static let log = OSLog(subsystem: "dev.opendive", category: .pointsOfInterest)
    public static let signposter = OSSignposter(logHandle: log)

    @discardableResult
    public static func interval<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let id = signposter.makeSignpostID()
        let state = signposter.beginInterval(name, id: id)
        defer { signposter.endInterval(name, state) }
        return try body()
    }
}

// MARK: - Redaction

public enum TracePrivacy: String, Codable, Sendable, CaseIterable {
    /// Structure, timings, decisions and risk only; free text (typed text, transcripts, screen
    /// text, summaries) is replaced with its length.
    case redacted
    /// Research mode (opt-in): full event text. Never pixels or audio.
    case full
}

enum Redactor {
    /// Keys whose string values are structural (enums, identifiers, model names) and safe to keep.
    /// Every other string — typed text, element names, screen text, transcripts, summaries,
    /// error details — is replaced by its length. Allowlisting means new fields are redacted by default.
    static let keep: Set<String> = ["role", "provider", "model", "decision", "risk", "from", "to", "outcome", "mode",
                                    "architecture", "route", "chosen", "kind", "id", "sessionID", "taskID", "actionID",
                                    "batchID", "callID", "rule", "level", "button", "result", "sources", "stopReason",
                                    "shape", "mediaType"]

    static func redact(_ v: JSONValue, key: String? = nil) -> JSONValue {
        switch v {
        case .object(let o):
            var out: [String: JSONValue] = [:]
            for (k, x) in o { out[k] = redact(x, key: k) }
            return .object(out)
        case .array(let a):
            return .array(a.map { redact($0, key: key) })
        case .string(let s):
            guard let key, !s.isEmpty else { return v }
            if keep.contains(key) { return v }
            if key == "status", let i = s.firstIndex(of: ":") { return .string(String(s[..<i]) + ": ‹redacted›") }
            if key == "status" { return v }
            return .string("‹redacted \(s.count) chars›")
        default:
            return v
        }
    }
}

// MARK: - SQLite trace store

/// Append-only local trace store. Writes happen on a private serial queue so publishing an event
/// never blocks the agent. Raw screenshots and audio are never stored.
public final class TraceStore: @unchecked Sendable {
    public let url: URL
    public let privacy: TracePrivacy
    private var db: OpaquePointer?
    private var insert: OpaquePointer?
    private let queue = DispatchQueue(label: "dev.opendive.trace", qos: .utility)
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }()

    public init(url: URL, privacy: TracePrivacy) throws {
        self.url = url
        self.privacy = privacy
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw ProviderError.invalidResponse("cannot open trace store at \(url.path)")
        }
        try exec("""
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        CREATE TABLE IF NOT EXISTS events(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts_ns INTEGER NOT NULL,
            session TEXT NOT NULL,
            task TEXT,
            kind TEXT NOT NULL,
            payload TEXT NOT NULL,
            privacy TEXT NOT NULL,
            created_at INTEGER NOT NULL DEFAULT (CAST(strftime('%s','now') AS INTEGER))
        );
        CREATE INDEX IF NOT EXISTS events_task ON events(task, ts_ns);
        CREATE INDEX IF NOT EXISTS events_created ON events(created_at);
        """)
        guard sqlite3_prepare_v2(db, "INSERT INTO events(ts_ns, session, task, kind, payload, privacy) VALUES (?,?,?,?,?,?)", -1, &insert, nil) == SQLITE_OK else {
            throw ProviderError.invalidResponse("cannot prepare insert")
        }
        // Files containing traces are excluded from backups and readable only by the user.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        var u = url
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try? u.setResourceValues(rv)
    }

    deinit {
        queue.sync {
            sqlite3_finalize(insert)
            sqlite3_close(db)
        }
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw ProviderError.invalidResponse("sqlite: \(m)")
        }
    }

    /// Attach to an event bus as a sink.
    public func attach(to bus: EventBus) {
        bus.addSink { [weak self] e in self?.record(e) }
    }

    public func record(_ e: AgentEvent) {
        queue.async { [self] in
            guard let data = try? encoder.encode(e.kind), var v = try? JSONValue.parse(data) else { return }
            if privacy == .redacted { v = Redactor.redact(v) }
            let payload = v.compactString()
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_reset(insert)
            sqlite3_bind_int64(insert, 1, Int64(bitPattern: e.timestampNs))
            sqlite3_bind_text(insert, 2, e.sessionID.uuidString, -1, SQLITE_TRANSIENT)
            if let t = e.taskID { sqlite3_bind_text(insert, 3, t.uuidString, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(insert, 3) }
            sqlite3_bind_text(insert, 4, e.kindName, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(insert, 5, payload, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(insert, 6, privacy.rawValue, -1, SQLITE_TRANSIENT)
            sqlite3_step(insert)
        }
    }

    /// Blocks until queued writes are on disk.
    public func flush() { queue.sync {} }

    public struct Row: Sendable, Hashable {
        public var tsNs: UInt64
        public var task: String?
        public var kind: String
        public var payload: String
    }

    public func rows(task: UUID? = nil, limit: Int = 10_000) -> [Row] {
        flush()
        return queue.sync {
            var stmt: OpaquePointer?
            let sql = task == nil ? "SELECT ts_ns, task, kind, payload FROM events ORDER BY id DESC LIMIT ?"
                                  : "SELECT ts_ns, task, kind, payload FROM events WHERE task = ? ORDER BY id LIMIT ?"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            if let task {
                sqlite3_bind_text(stmt, 1, task.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            } else {
                sqlite3_bind_int(stmt, 1, Int32(limit))
            }
            var out: [Row] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(Row(tsNs: UInt64(bitPattern: sqlite3_column_int64(stmt, 0)),
                               task: sqlite3_column_text(stmt, 1).map { String(cString: $0) },
                               kind: String(cString: sqlite3_column_text(stmt, 2)),
                               payload: String(cString: sqlite3_column_text(stmt, 3))))
            }
            return out
        }
    }

    /// Retention: deletes events older than `days` (wall-clock). Returns the number removed.
    @discardableResult
    public func purge(olderThanDays days: Int, now: Date = Date()) -> Int {
        flush()
        return queue.sync {
            let cutoff = Int64(now.timeIntervalSince1970) - Int64(max(0, days)) * 86_400
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM events WHERE created_at < ?", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, cutoff)
            sqlite3_step(stmt)
            return Int(sqlite3_changes(db))
        }
    }

    /// Deletes all stored traces (user-facing "Delete research data").
    public func deleteAll() throws {
        try queue.sync { try exec("DELETE FROM events; VACUUM;") }
    }
}

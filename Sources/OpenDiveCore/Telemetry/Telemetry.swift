import Foundation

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

// MARK: - Redaction

public enum TracePrivacy: String, Codable, Sendable, CaseIterable {
    /// Structure, timings, decisions and risk only; free text (typed text, transcripts, screen
    /// text, summaries) is replaced with its length.
    case redacted
    /// Research mode (opt-in): full event text. Never pixels or audio.
    case full
}

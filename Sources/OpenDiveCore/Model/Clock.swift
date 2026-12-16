import Foundation

/// Monotonic time source in nanoseconds. Injected everywhere timing matters so that
/// algorithms (settle detection, rate limiting, sampling) are deterministic under test.
public protocol MonotonicClock: Sendable {
    func nowNs() -> UInt64
}

public struct SystemMonotonicClock: MonotonicClock {
    public init() {}
    #if os(Windows)
    private static let origin = ContinuousClock.now
    public func nowNs() -> UInt64 {
        let delta = Self.origin.duration(to: .now).components
        return UInt64(delta.seconds) * 1_000_000_000 + UInt64(delta.attoseconds / 1_000_000_000)
    }
    #else
    public func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    #endif
}

/// Manually advanced clock for tests and simulations.
public final class ManualClock: MonotonicClock, @unchecked Sendable {
    private let lock = NSLock()
    private var t: UInt64

    public init(startNs: UInt64 = 1_000_000_000) { t = startNs }

    public func nowNs() -> UInt64 { lock.withLock { t } }

    public func advance(ms: Double) { lock.withLock { t += UInt64(ms * 1_000_000) } }

    public func advance(ns: UInt64) { lock.withLock { t += ns } }
}

public extension UInt64 {
    /// Milliseconds elapsed from `start` (a nanosecond timestamp) to `self`.
    func msSince(_ start: UInt64) -> Double { Double(self &- start) / 1_000_000 }
}

public enum Durations {
    public static func ns(ms: Double) -> UInt64 { UInt64(max(ms, 0) * 1_000_000) }
}

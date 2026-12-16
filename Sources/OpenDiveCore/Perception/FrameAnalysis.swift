import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// 8-bit grayscale raster. The capture layer produces small thumbnails (e.g. 160x100) of each
/// frame with vImage; all change detection runs on these, never on full-resolution pixels.
public struct GrayImage: Sendable, Hashable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height, "pixel count mismatch")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, pixels: [UInt8](repeating: fill, count: width * height))
    }

    @inline(__always) public subscript(x: Int, y: Int) -> UInt8 {
        get { pixels[y * width + x] }
        set { pixels[y * width + x] = newValue }
    }

    /// Area-average downsample (pure Swift reference; the capture layer uses vImage).
    public func downsampled(width w: Int, height h: Int) -> GrayImage {
        var out = [UInt8](repeating: 0, count: w * h)
        for oy in 0..<h {
            let y0 = oy * height / h, y1 = max((oy + 1) * height / h, y0 + 1)
            for ox in 0..<w {
                let x0 = ox * width / w, x1 = max((ox + 1) * width / w, x0 + 1)
                var sum = 0
                for y in y0..<y1 { for x in x0..<x1 { sum += Int(pixels[y * width + x]) } }
                out[oy * w + ox] = UInt8(sum / ((y1 - y0) * (x1 - x0)))
            }
        }
        return GrayImage(width: w, height: h, pixels: out)
    }

    /// Fills a rectangle (inclusive-exclusive) — used by tests and the simulator.
    public mutating func fill(x: Int, y: Int, w: Int, h: Int, value: UInt8) {
        for yy in max(0, y)..<min(height, y + h) { for xx in max(0, x)..<min(width, x + w) { self[xx, yy] = value } }
    }
}

public enum PerceptualHash {
    /// 64-bit difference hash: compares horizontally adjacent pixels of a 9x8 downsample.
    /// Robust to uniform brightness changes and tiny shifts; changes when layout changes.
    public static func dHash(_ img: GrayImage) -> UInt64 {
        let s = (img.width == 9 && img.height == 8) ? img : img.downsampled(width: 9, height: 8)
        var h: UInt64 = 0
        var bit: UInt64 = 1
        for y in 0..<8 {
            for x in 0..<8 {
                if s[x, y] < s[x + 1, y] { h |= bit }
                bit <<= 1
            }
        }
        return h
    }

    public static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }
}

/// Per-tile mean luminance grid: a cheap, spatially resolved frame signature.
public struct TileSignature: Sendable, Hashable {
    public let cols: Int
    public let rows: Int
    public let means: [UInt8]

    public init(image: GrayImage, cols: Int, rows: Int) {
        let s = image.downsampled(width: cols, height: rows)
        self.cols = cols
        self.rows = rows
        self.means = s.pixels
    }
}

public struct FrameChange: Sendable, Hashable {
    /// Indices of tiles whose mean luminance changed beyond threshold.
    public var changedTiles: [Int]
    /// Fraction of tiles changed (0…1).
    public var magnitude: Double
    /// Union of changed tiles in normalized frame coordinates (0…1), nil when unchanged.
    public var changedRegion: CGRect?
    public var hashDistance: Int
    /// True when the frame is perceptually identical to the previous one.
    public var isDuplicate: Bool

    public init(changedTiles: [Int], magnitude: Double, changedRegion: CGRect?, hashDistance: Int, isDuplicate: Bool) {
        self.changedTiles = changedTiles
        self.magnitude = magnitude
        self.changedRegion = changedRegion
        self.hashDistance = hashDistance
        self.isDuplicate = isDuplicate
    }
}

/// Detects screen changes between consecutive frame signatures and suppresses duplicates.
public struct FrameChangeDetector: Sendable {
    public var tileThreshold: Int
    public var duplicateHashDistance: Int
    private var previous: (TileSignature, UInt64)?

    public init(tileThreshold: Int = 6, duplicateHashDistance: Int = 0) {
        self.tileThreshold = tileThreshold
        self.duplicateHashDistance = duplicateHashDistance
    }

    public mutating func reset() { previous = nil }

    public mutating func ingest(_ sig: TileSignature, hash: UInt64) -> FrameChange {
        defer { previous = (sig, hash) }
        guard let (prev, prevHash) = previous, prev.cols == sig.cols, prev.rows == sig.rows else {
            return FrameChange(changedTiles: Array(0..<(sig.cols * sig.rows)), magnitude: 1,
                               changedRegion: CGRect(x: 0, y: 0, width: 1, height: 1), hashDistance: 64, isDuplicate: false)
        }
        var changed: [Int] = []
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for i in 0..<sig.means.count where abs(Int(sig.means[i]) - Int(prev.means[i])) > tileThreshold {
            changed.append(i)
            let x = i % sig.cols, y = i / sig.cols
            minX = min(minX, x); minY = min(minY, y); maxX = max(maxX, x); maxY = max(maxY, y)
        }
        let dist = PerceptualHash.hamming(hash, prevHash)
        let region: CGRect? = changed.isEmpty ? nil : CGRect(
            x: Double(minX) / Double(sig.cols), y: Double(minY) / Double(sig.rows),
            width: Double(maxX - minX + 1) / Double(sig.cols), height: Double(maxY - minY + 1) / Double(sig.rows))
        return FrameChange(changedTiles: changed, magnitude: Double(changed.count) / Double(sig.means.count),
                           changedRegion: region, hashDistance: dist,
                           isDuplicate: changed.isEmpty && dist <= duplicateHashDistance)
    }
}

/// Decides when the UI has "settled" after an action, replacing fixed post-action sleeps.
///
/// Settled = (a change was observed and no further change for `quietMs`) OR (no change at all
/// within `noChangeGraceMs`, i.e. the action had no visible effect) OR `maxWaitMs` elapsed.
public struct SettlePolicy: Codable, Sendable, Hashable {
    public var quietMs: Double
    public var noChangeGraceMs: Double
    public var maxWaitMs: Double
    /// Changes smaller than this (fraction of tiles) are ignored: cursor blink, clock ticks.
    public var minMagnitude: Double

    public init(quietMs: Double = 120, noChangeGraceMs: Double = 250, maxWaitMs: Double = 3000, minMagnitude: Double = 0.002) {
        self.quietMs = quietMs
        self.noChangeGraceMs = noChangeGraceMs
        self.maxWaitMs = maxWaitMs
        self.minMagnitude = minMagnitude
    }

    public static let `default` = SettlePolicy()
}

public enum SettleStatus: Sendable, Hashable {
    case waiting
    case settled(afterMs: Double, sawChange: Bool)
    case timedOut(afterMs: Double)
}

public struct SettleTracker: Sendable {
    public let policy: SettlePolicy
    public let startNs: UInt64
    private(set) var lastChangeNs: UInt64?
    public private(set) var changeCount = 0

    public init(policy: SettlePolicy, startNs: UInt64) {
        self.policy = policy
        self.startNs = startNs
    }

    public mutating func record(change: FrameChange, atNs: UInt64) {
        guard !change.isDuplicate, change.magnitude >= policy.minMagnitude else { return }
        lastChangeNs = atNs
        changeCount += 1
    }

    public func status(nowNs: UInt64) -> SettleStatus {
        let elapsed = nowNs.msSince(startNs)
        if let last = lastChangeNs {
            if nowNs.msSince(last) >= policy.quietMs { return .settled(afterMs: elapsed, sawChange: true) }
        } else if elapsed >= policy.noChangeGraceMs {
            return .settled(afterMs: elapsed, sawChange: false)
        }
        if elapsed >= policy.maxWaitMs { return .timedOut(afterMs: elapsed) }
        return .waiting
    }
}

/// Separates local observation frequency from model input frequency: decides which frames are
/// worth sending to a (remote) model.
public struct AdaptiveFrameSampler: Sendable {
    public struct Config: Codable, Sendable, Hashable {
        /// Never send frames closer together than this.
        public var minIntervalMs: Double = 250
        /// Send a heartbeat frame at least this often while a session is active (0 disables).
        public var heartbeatMs: Double = 0
        /// Minimum change magnitude that makes a frame "interesting".
        public var significantMagnitude: Double = 0.01
        /// Only send once the screen has been stable this long after a significant change.
        public var settleQuietMs: Double = 120
        public init() {}
    }

    public var config: Config
    private var lastSentNs: UInt64?
    private var pendingSince: UInt64?
    private var lastChangeNs: UInt64?
    public private(set) var framesSeen = 0
    public private(set) var framesSent = 0

    public init(config: Config = Config()) { self.config = config }

    public enum Decision: Sendable, Hashable { case send(reason: String), skip }

    /// Feed every locally observed frame; returns whether to transmit the current frame now.
    public mutating func ingest(change: FrameChange, atNs: UInt64) -> Decision {
        framesSeen += 1
        if !change.isDuplicate && change.magnitude >= config.significantMagnitude {
            pendingSince = pendingSince ?? atNs
            lastChangeNs = atNs
        }
        return decide(atNs: atNs)
    }

    /// Call periodically (no new frame) to release a pending frame once the screen settles.
    public mutating func tick(atNs: UInt64) -> Decision { decide(atNs: atNs) }

    private mutating func decide(atNs: UInt64) -> Decision {
        let sinceSent = lastSentNs.map { atNs.msSince($0) } ?? .infinity
        guard sinceSent >= config.minIntervalMs else { return .skip }
        if pendingSince != nil, let lc = lastChangeNs, atNs.msSince(lc) >= config.settleQuietMs {
            return markSent(atNs, "settled-change")
        }
        if config.heartbeatMs > 0, sinceSent >= config.heartbeatMs { return markSent(atNs, "heartbeat") }
        return .skip
    }

    private mutating func markSent(_ t: UInt64, _ reason: String) -> Decision {
        lastSentNs = t
        pendingSince = nil
        framesSent += 1
        return .send(reason: reason)
    }

    public var transmissionRatio: Double { framesSeen == 0 ? 0 : Double(framesSent) / Double(framesSeen) }
}

/// Fixed-capacity ring buffer; when full, the oldest element is overwritten (bounded memory,
/// drop-oldest backpressure for capture pipelines).
public struct RingBuffer<Element: Sendable>: Sendable {
    private var storage: [Element?]
    private var head = 0
    public private(set) var count = 0
    public private(set) var dropped = 0

    public init(capacity: Int) {
        precondition(capacity > 0)
        storage = Array(repeating: nil, count: capacity)
    }

    public var capacity: Int { storage.count }

    public mutating func append(_ e: Element) {
        let idx = (head + count) % capacity
        if count == capacity {
            storage[head] = e
            head = (head + 1) % capacity
            dropped += 1
        } else {
            storage[idx] = e
            count += 1
        }
    }

    public var last: Element? { count == 0 ? nil : storage[(head + count - 1) % capacity] }

    public var elements: [Element] { (0..<count).compactMap { storage[(head + $0) % capacity] } }

    public mutating func removeAll() {
        storage = Array(repeating: nil, count: capacity)
        head = 0
        count = 0
    }
}

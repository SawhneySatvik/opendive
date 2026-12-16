import Foundation
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import OpenDiveCore

public enum Displays {
    /// Active displays in global top-left-origin points.
    public static func current() -> [DisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &n) == .success else { return [] }
        return ids.prefix(Int(n)).map { id in
            let b = CGDisplayBounds(id)
            let pw = CGDisplayPixelsWide(id)
            let scale = (CGDisplayCopyDisplayMode(id).map { Double($0.pixelWidth) / Double($0.width) }) ?? (b.width > 0 ? Double(pw) / b.width : 1)
            return DisplayInfo(id: id, frame: b, scale: scale, isMain: CGDisplayIsMain(id) != 0)
        }
    }
}

enum HostTime {
    static let timebase: mach_timebase_info_data_t = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return t
    }()
    static func ns(fromMach t: UInt64) -> UInt64 { t &* UInt64(timebase.numer) / UInt64(timebase.denom) }
}

/// Continuous, low-resolution screen observation for change detection plus on-demand
/// full-resolution screenshots for models. OpenDive's own windows (panel, overlays, agent
/// cursor) are excluded from both.
public final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public struct Stats: Sendable, Codable {
        public var running: Bool
        public var framesDelivered: Int
        public var framesComplete: Int
        public var framesIdle: Int
        public var changes: Int
        public var processing: LatencySummary
        public var frameLatency: LatencySummary
        public var observedFPS: Double
    }

    struct ChangeRecord { var ns: UInt64; var rects: [CGRect]; var magnitude: Double }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.opendive.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var display: DisplayInfo?
    private var detector = FrameChangeDetector()
    private var changes = RingBuffer<ChangeRecord>(capacity: 1024)
    private var processingMs = RingBuffer<Double>(capacity: 2048)
    private var latencyMs = RingBuffer<Double>(capacity: 2048)
    private var delivered = 0, complete = 0, idle = 0, changeCount = 0
    private var firstFrameNs: UInt64?
    private var lastHash: UInt64 = 0
    private var sequence: UInt64 = 0
    private let clock = SystemMonotonicClock()
    public let analysisSize = (width: 256, height: 160)

    public override init() { super.init() }

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    public var isRunning: Bool { lock.withLock { stream != nil } }

    public func start(displayID: CGDirectDisplayID? = nil, fps: Int = 30) async throws {
        guard Self.hasPermission else { throw PlatformError("Screen Recording permission has not been granted") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let target = displayID ?? CGMainDisplayID()
        guard let d = content.displays.first(where: { $0.displayID == target }) ?? content.displays.first else {
            throw PlatformError("no display available for capture")
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: d, excludingApplications: own, exceptingWindows: [])
        let cfg = SCStreamConfiguration()
        cfg.width = analysisSize.width
        cfg.height = analysisSize.height
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, fps)))
        cfg.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange  // luma plane = grayscale, no conversion
        cfg.showsCursor = false
        cfg.queueDepth = 4
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await s.startCapture()
        let info = Displays.current().first { $0.id == d.displayID }
        lock.withLock {
            stream = s; display = info; detector.reset(); firstFrameNs = nil
            delivered = 0; complete = 0; idle = 0; changeCount = 0
            processingMs = RingBuffer(capacity: 2048)
            latencyMs = RingBuffer(capacity: 2048)
            changes = RingBuffer(capacity: 1024)
        }
    }

    public func stop() async {
        let s = lock.withLock { () -> SCStream? in defer { stream = nil }; return stream }
        try? await s?.stopCapture()
    }

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        lock.withLock { self.stream = nil }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sb.isValid else { return }
        let t0 = clock.nowNs()
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first, let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw) else { return }
        lock.withLock {
            delivered += 1
            if firstFrameNs == nil { firstFrameNs = t0 }
        }
        guard status == .complete else {
            if status == .idle { lock.withLock { idle += 1 } }  // WindowServer: nothing changed
            return
        }
        if let mach = info[.displayTime] as? UInt64 {
            let lat = Double(Int64(bitPattern: t0 &- HostTime.ns(fromMach: mach))) / 1e6
            if lat >= 0 && lat < 1000 { lock.withLock { latencyMs.append(lat) } }
        }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0), stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        var px = [UInt8](repeating: 0, count: w * h)
        let src = base.assumingMemoryBound(to: UInt8.self)
        px.withUnsafeMutableBufferPointer { dst in
            for y in 0..<h { (dst.baseAddress! + y * w).update(from: src + y * stride, count: w) }
        }
        let gray = GrayImage(width: w, height: h, pixels: px)
        let sig = TileSignature(image: gray, cols: 32, rows: 20)
        let hash = PerceptualHash.dHash(gray)
        // WindowServer dirty rects (display points) — precise change regions at zero cost.
        let dirty: [CGRect] = (info[.dirtyRects] as? [NSDictionary])?.compactMap { CGRect(dictionaryRepresentation: $0) } ?? []
        lock.withLock {
            sequence += 1
            let c = detector.ingest(sig, hash: hash)
            lastHash = hash
            if !c.isDuplicate && c.magnitude > 0 {
                changeCount += 1
                let d = display
                // Map to global points: dirty rects are in capture pixels of the analysis frame.
                var rects: [CGRect] = []
                if let d {
                    let sx = d.frame.width / Double(w), sy = d.frame.height / Double(h)
                    if !dirty.isEmpty {
                        rects = dirty.map { CGRect(x: d.frame.minX + $0.minX * sx, y: d.frame.minY + $0.minY * sy, width: $0.width * sx, height: $0.height * sy) }
                    } else if let r = c.changedRegion {
                        rects = [CGRect(x: d.frame.minX + r.minX * d.frame.width, y: d.frame.minY + r.minY * d.frame.height,
                                        width: r.width * d.frame.width, height: r.height * d.frame.height)]
                    }
                }
                changes.append(ChangeRecord(ns: t0, rects: rects, magnitude: c.magnitude))
            }
            complete += 1
            processingMs.append(clock.nowNs().msSince(t0))
        }
    }

    public var stats: Stats {
        lock.withLock {
            let secs = firstFrameNs.map { clock.nowNs().msSince($0) / 1000 } ?? 0
            return Stats(running: stream != nil, framesDelivered: delivered, framesComplete: complete, framesIdle: idle, changes: changeCount,
                         processing: LatencySummary(processingMs.elements), frameLatency: LatencySummary(latencyMs.elements),
                         observedFPS: secs > 0 ? Double(delivered) / secs : 0)
        }
    }

    public var latestFrame: FrameDescriptor? {
        lock.withLock {
            guard let d = display, sequence > 0 else { return nil }
            return FrameDescriptor(sequence: sequence, timestampNs: changes.elements.last?.ns ?? 0, displayID: d.id,
                                   pixelWidth: Int(d.frame.width * d.scale), pixelHeight: Int(d.frame.height * d.scale),
                                   perceptualHash: lastHash, changeMagnitude: changes.elements.last?.magnitude ?? 0)
        }
    }

    /// True if pixels inside `rect` (global points) changed after `sinceNs`; nil when not streaming.
    public func regionChanged(_ rect: CGRect, sinceNs: UInt64) -> Bool? {
        lock.withLock {
            guard stream != nil else { return nil }
            return changes.elements.contains { c in c.ns > sinceNs && (c.rects.isEmpty || c.rects.contains { $0.intersects(rect) }) }
        }
    }

    func observedMutation(at target: CGRect?, during interval: ClosedRange<UInt64>, minMagnitude: Double) -> Bool {
        guard let target, !target.isEmpty else { return false }
        return lock.withLock {
            stream != nil && changes.elements.contains { c in
                interval.contains(c.ns) && c.magnitude >= minMagnitude && c.rects.contains { $0.intersects(target) }
            }
        }
    }

    /// Change-driven settle detection; falls back to a fixed grace delay when not streaming.
    public func waitForSettle(sinceNs: UInt64, policy: SettlePolicy) async -> SettleStatus {
        guard isRunning else {
            try? await Task.sleep(nanoseconds: Durations.ns(ms: policy.noChangeGraceMs))
            return .settled(afterMs: policy.noChangeGraceMs, sawChange: false)
        }
        var tracker = SettleTracker(policy: policy, startNs: sinceNs)
        var seen = Set<UInt64>()
        while true {
            let recent = lock.withLock { changes.elements.filter { $0.ns >= sinceNs } }
            for c in recent where !seen.contains(c.ns) {
                seen.insert(c.ns)
                tracker.record(change: FrameChange(changedTiles: [0], magnitude: c.magnitude, changedRegion: nil, hashDistance: 1, isDuplicate: false), atNs: c.ns)
            }
            let s = tracker.status(nowNs: clock.nowNs())
            if case .waiting = s { try? await Task.sleep(nanoseconds: 8_000_000); continue }
            return s
        }
    }

    /// Full-resolution screenshot of a display (or a region in global points), resized for a model.
    public func screenshot(limits: ImageLimits, preferredLongEdge: Int?, region: CGRect?, format: ImageEncoding.Format = .jpeg) async throws -> (EncodedImage, Double) {
        let t0 = clock.nowNs()
        let frame = try await captureImage(limits: limits, preferredLongEdge: preferredLongEdge, region: region)
        let cg = frame.image
        let data = try ImageEncoding.encode(cg, size: (cg.width, cg.height), format: format)
        let img = EncodedImage(data: data, mediaType: format == .jpeg ? "image/jpeg" : "image/png",
                               space: ImageSpace(imageSize: CGSize(width: cg.width, height: cg.height), screenRect: frame.area))
        return (img, clock.nowNs().msSince(t0))
    }

    struct Capture: Sendable {
        let image: CGImage
        let area: CGRect
        let display: DisplayInfo
        let windowID: UInt32?
    }

    /// Keep the clipped global rectangle with the pixels. A window straddling
    /// two displays must never stretch recognition boxes across the missing half.
    func captureImage(limits: ImageLimits, preferredLongEdge: Int?, region: CGRect?,
                      window: WindowSnapshot? = nil, cursor: Bool = true) async throws -> Capture {
        guard Self.hasPermission else { throw PlatformError("Screen Recording permission has not been granted") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displays = Displays.current()
        let info = region.flatMap { CoordinateConversion.display(containing: CGPoint(x: $0.midX, y: $0.midY), in: displays) }
            ?? displays.first(where: \.isMain) ?? displays.first
        guard let info, let d = content.displays.first(where: { $0.displayID == info.id }) else { throw PlatformError("no display") }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: d, excludingApplications: own, exceptingWindows: [])
        let area = (region ?? info.frame).intersection(info.frame)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { throw PlatformError("Empty capture region") }
        let size = ImageSizing.modelInputSize(sourceWidth: Int(area.width * info.scale), sourceHeight: Int(area.height * info.scale),
                                              limits: limits, preferredLongEdge: preferredLongEdge)
        let cfg = SCStreamConfiguration()
        cfg.width = size.width
        cfg.height = size.height
        cfg.showsCursor = cursor
        if region != nil { cfg.sourceRect = area.offsetBy(dx: -info.frame.minX, dy: -info.frame.minY) }
        let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        let matches = window.map { w in
            content.windows.filter { $0.owningApplication?.processID == w.appPID && $0.frame == w.frame &&
                (w.windowID == nil || w.windowID == $0.windowID) }
        } ?? []
        return Capture(image: cg, area: area, display: info, windowID: matches.count == 1 ? matches.first?.windowID : nil)
    }
}

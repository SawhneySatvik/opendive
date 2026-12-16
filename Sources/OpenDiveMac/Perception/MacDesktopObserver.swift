import Foundation
import AppKit
import ScreenCaptureKit
import OpenDiveCore

/// The live macOS perception engine: accessibility tree + continuous change detection +
/// on-demand screenshots + optional OCR, unified into versioned `DesktopState`s.
public final class MacDesktopObserver: DesktopObserver, @unchecked Sendable {
    public let ax: AccessibilityInspector
    public let capture: ScreenCaptureEngine
    private let lock = NSLock()
    private var version: UInt64 = 0
    private var appCache: [String] = []
    private let clock = SystemMonotonicClock()
    public var screenshotFormat: ImageEncoding.Format = .jpeg
    /// Run OCR automatically when the accessibility tree exposes too few named controls.
    public var ocrWhenSparse = true
    let recognition = OCRCache()
    /// Rolling timings for the performance report.
    private var timings: [String: RingBuffer<Double>] = [:]

    public init(ax: AccessibilityInspector = AccessibilityInspector(), capture: ScreenCaptureEngine = ScreenCaptureEngine()) {
        self.ax = ax
        self.capture = capture
    }

    func note(_ key: String, _ ms: Double) {
        lock.withLock {
            var r = timings[key] ?? RingBuffer<Double>(capacity: 1024)
            r.append(ms)
            timings[key] = r
        }
    }

    public func timingSummary() -> [String: LatencySummary] {
        lock.withLock { timings.mapValues { LatencySummary($0.elements) } }
    }

    public func observe(_ options: ObservationOptions) async throws -> DesktopState {
        let t0 = clock.nowNs()
        let front = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        let app = front.map { AppIdentity(bundleID: $0.bundleIdentifier, name: $0.localizedName ?? "App", pid: $0.processIdentifier) }
        let displays = Displays.current()
        var timings: [String: Double] = [:]
        var windows: [WindowSnapshot] = []
        var elements: [UIElementSnapshot] = []
        var complete = false
        var sources: Set<PerceptionSource> = []
        if options.includeAccessibility, let app, AccessibilityInspector.isTrusted, app.pid != getpid() {
            let snap = ax.snapshot(pid: app.pid, maxElements: options.maxElements, budgetMs: options.timeBudgetMs)
            windows = snap.windows
            elements = snap.elements
            complete = snap.complete
            timings["ax_ms"] = snap.elapsedMs
            note("ax_ms", snap.elapsedMs)
            sources.insert(.accessibility)
        }
        var ocr: [OCRSpan] = []
        let sparse = ocrWhenSparse && elements.filter { $0.isActionable && !$0.displayName.isEmpty }.count < 6
        if options.includeOCR || sparse, ScreenCaptureEngine.hasPermission {
            let t = clock.nowNs()
            let window = windows.first(where: \.isFocused)
            let area = window?.frame ?? displays.first(where: \.isMain)?.frame ?? .zero
            if area.width > 1, let frame = try? await capture.captureImage(limits: .generic, preferredLongEdge: 1600,
                                                                          region: area, window: window, cursor: false) {
                try Task.checkCancellation()
                let start = clock.nowNs()
                let captureMs = start.msSince(t)
                timings["ocr_capture_ms"] = captureMs
                note("ocr_capture_ms", captureMs)
                let targets: TargetedOCR
                if let window, complete, window.appPID == app?.pid, windows.first == window,
                   !windows.contains(where: \.isModal), frame.windowID != nil {
                    targets = TargetedOCR(elements: elements, window: window, area: frame.area)
                } else { targets = TargetedOCR() }
                if let result = try? recognition.read(frame, window: window, targets: targets),
                   await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) == app?.pid {
                    ocr = result.spans
                    sources.insert(.ocr)
                    let stage = result.hit ? "ocr_reuse_ms" : "ocr_recognize_ms"
                    let stageMs = clock.nowNs().msSince(start)
                    timings[stage] = stageMs
                    note(stage, stageMs)
                    if result.crops > 0 {
                        // A subinterval of ocr_recognize_ms.
                        timings["ocr_accurate_crop_ms"] = result.cropMs
                        note("ocr_accurate_crop_ms", result.cropMs)
                    }
                }
            }
            try Task.checkCancellation()
            timings["ocr_ms"] = clock.nowNs().msSince(t)
            note("ocr_ms", timings["ocr_ms"]!)
        }
        if capture.isRunning { sources.insert(.frame) }
        let v = lock.withLock { () -> UInt64 in version += 1; return version }
        let total = clock.nowNs().msSince(t0)
        timings["observe_ms"] = total
        note("observe_ms", total)
        return DesktopState(version: v, capturedAtNs: t0, displays: displays, frontmostApp: app,
                            focusedWindow: windows.first(where: \.isFocused) ?? windows.first, windows: windows, elements: elements,
                            ocr: ocr, frame: capture.latestFrame, accessibilityComplete: complete, sources: sources, timings: timings)
    }

    public func screenshot(limits: ImageLimits, preferredLongEdge: Int?, region: CGRect?) async throws -> EncodedImage {
        let (img, ms) = try await capture.screenshot(limits: limits, preferredLongEdge: preferredLongEdge, region: region, format: screenshotFormat)
        note("screenshot_ms", ms)
        return img
    }

    public func waitForSettle(sinceNs: UInt64, policy: SettlePolicy) async -> SettleStatus {
        await capture.waitForSettle(sinceNs: sinceNs, policy: policy)
    }

    public func regionChanged(_ rect: CGRect, sinceNs: UInt64) async -> Bool? {
        capture.regionChanged(rect, sinceNs: sinceNs)
    }

    public func observedMutation(at target: CGRect?, during interval: ClosedRange<UInt64>, minMagnitude: Double) async -> Bool {
        capture.observedMutation(at: target, during: interval, minMagnitude: minMagnitude)
    }

    public func knownApps() async -> [String] {
        if let cached = lock.withLock({ appCache.isEmpty ? nil : appCache }) { return cached }
        var names = Set(await MainActor.run { NSWorkspace.shared.runningApplications.compactMap(\.localizedName) })
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"] {
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where f.hasSuffix(".app") {
                names.insert(String(f.dropLast(4)))
            }
        }
        let list = names.sorted()
        lock.withLock { appCache = list }
        return list
    }
}

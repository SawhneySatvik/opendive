import Foundation
import AppKit
import CoreGraphics
import OpenDiveCore

/// Watches the user's own keyboard and mouse while the agent acts. User input always wins:
/// any real input pauses the agent; Escape pressed twice within one second stops it. Agent events
/// carry `OpenDiveEventMarker` and are ignored. Listen-only: the monitor never modifies or
/// blocks events, and is only installed while a task is running.
public final class InterventionMonitor: @unchecked Sendable {
    public enum Signal: Sendable, Hashable {
        case userActivity(kind: String)
        case emergencyStop
    }

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var lastEscNs: UInt64 = 0
    private var lastMouse: CGPoint?
    private let clock = SystemMonotonicClock()
    private var handler: (@Sendable (Signal, UInt64) -> Void)?
    /// Detection latency samples: event timestamp → callback (µs).
    private var detection = RingBuffer<Double>(capacity: 512)
    /// Mouse movement below this distance (points) is ignored (hand tremor, trackpad noise).
    public var mouseThreshold: Double = 6

    public init() {}

    /// Listen-only event taps require Input Monitoring (or Accessibility) permission.
    public static var hasPermission: Bool { CGPreflightListenEventAccess() }

    public var detectionLatency: LatencySummary { lock.withLock { LatencySummary(detection.elements) } }

    public func start(_ handler: @escaping @Sendable (Signal, UInt64) -> Void) throws {
        guard lock.withLock({ tap == nil }) else { return }
        guard Self.hasPermission else { throw PlatformError("Input Monitoring permission is required to detect user intervention") }
        lock.withLock { self.handler = handler }
        let mask: CGEventMask = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .scrollWheel,
                                 .leftMouseDragged].reduce(0) { $0 | (1 << $1.rawValue) }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
                                        callback: { _, type, event, refcon in
            if let refcon { Unmanaged<InterventionMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: ctx) else { throw PlatformError("could not create the event tap") }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        let th = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()
            self.lock.withLock { self.runLoop = rl }
            CFRunLoopAddSource(rl, src, .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            CFRunLoopRun()
        }
        th.name = "dev.opendive.intervention"
        th.qualityOfService = .userInteractive
        lock.withLock { tap = t; source = src; thread = th }
        th.start()
    }

    public func stop() {
        let (t, rl) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
            defer { tap = nil; source = nil; thread = nil; runLoop = nil; handler = nil }
            return (tap, runLoop)
        }
        if let t { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        if let rl { CFRunLoopStop(rl) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let t = lock.withLock({ tap }) { CGEvent.tapEnable(tap: t, enable: true) }
            return
        }
        if event.getIntegerValueField(.eventSourceUserData) == OpenDiveEventMarker { return }  // our own input
        let now = clock.nowNs()
        let evNs = event.timestamp  // ns since boot, same base as DispatchTime.uptimeNanoseconds
        if evNs > 0 && evNs <= now { lock.withLock { detection.append(Double(now - evNs) / 1000) } }
        var signal: Signal?
        switch type {
        case .keyDown:
            if event.getIntegerValueField(.keyboardEventKeycode) == 53 {  // Escape
                let prev = lock.withLock { () -> UInt64 in defer { lastEscNs = now }; return lastEscNs }
                signal = now &- prev < 1_000_000_000 ? .emergencyStop : .userActivity(kind: "escape")
            } else {
                signal = .userActivity(kind: "keyboard")
            }
        case .mouseMoved, .leftMouseDragged:
            let p = event.location
            let moved = lock.withLock { () -> Bool in
                defer { lastMouse = p }
                guard let l = lastMouse else { return false }
                return hypot(p.x - l.x, p.y - l.y) >= mouseThreshold
            }
            if moved { signal = .userActivity(kind: "mouse") }
        default:
            signal = .userActivity(kind: "click")
        }
        if let signal, let h = lock.withLock({ handler }) { h(signal, now) }
    }
}

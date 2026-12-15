import Testing
import Synchronization
import Foundation
import CoreGraphics
@testable import OpenDiveCore

@Suite("Model")
struct ModelTests {
    @Test func keyComboParsesProviderSpellings() throws {
        let a = try #require(KeyCombo.parse("ctrl+shift+Z"))
        #expect(a.key == "z")
        #expect(Set(a.modifiers) == [.control, .shift])
        #expect(KeyCombo.parse("Return")?.key == "return")
        #expect(KeyCombo.parse("enter")?.key == "return")
        #expect(KeyCombo.parse("super+c")?.modifiers == [.command])
        #expect(KeyCombo.parse("cmd+s") == KeyCombo(key: "s", modifiers: [.command]))
        #expect(KeyCombo.parse("cmd+notakey")?.isValid != true)
    }

    @Test func imageTokensMatchPatchFormula() {
        #expect(ImageSizing.tokens(width: 28, height: 28) == 1)
        #expect(ImageSizing.tokens(width: 29, height: 28) == 2)
        #expect(ImageSizing.tokens(width: 1440, height: 900) == 52 * 33)
    }

    @Test func fittedSizeRespectsProviderLimits() {
        for (w, h) in [(2880, 1800), (5120, 2880), (1440, 900), (3840, 1600)] {
            let s = ImageSizing.fittedSize(width: w, height: h, limits: .claudeHighRes)
            #expect(max(s.width, s.height) <= 2576)
            #expect(ImageSizing.tokens(width: s.width, height: s.height) <= 4784)
            // Aspect ratio preserved within rounding.
            #expect(abs(Double(s.width) / Double(s.height) - Double(w) / Double(h)) < 0.02)
        }
        let small = ImageSizing.fittedSize(width: 800, height: 600, limits: .claudeHighRes)
        #expect(small.width == 800 && small.height == 600)
    }

    @Test func imageSpaceRoundTrips() {
        let space = ImageSpace(imageSize: CGSize(width: 1280, height: 800), screenRect: CGRect(x: 100, y: 50, width: 1440, height: 900))
        let p = CGPoint(x: 640, y: 400)
        let screen = space.toScreen(p)
        #expect(abs(screen.x - 820) < 0.01 && abs(screen.y - 500) < 0.01)
        let back = space.toImage(screen)
        #expect(abs(back.x - p.x) < 0.01 && abs(back.y - p.y) < 0.01)
        #expect(!space.contains(imagePoint: CGPoint(x: 1281, y: 10)))
    }

    @Test func jsonExtractsObjectAfterReasoning() throws {
        let raw = "<think>I should press the button {not json}</think>\n```json\n{\"status\": \"done\", \"actions\": []}\n```"
        let v = try #require(JSONValue.extractObject(from: raw))
        #expect(v["status"]?.stringValue == "done")
    }

    @Test func desktopStateHitTestPrefersDeepest() {
        let outer = UIElementSnapshot(id: ElementID("a"), ordinal: 1, role: "AXGroup", frame: CGRect(x: 0, y: 0, width: 500, height: 500), depth: 1)
        let inner = UIElementSnapshot(id: ElementID("b"), ordinal: 2, role: "AXButton", title: "OK", frame: CGRect(x: 10, y: 10, width: 50, height: 20), depth: 2)
        let s = DesktopState(version: 1, capturedAtNs: 0, elements: [outer, inner])
        #expect(s.hitTest(CGPoint(x: 20, y: 20))?.id == inner.id)
        #expect(s.hitTest(CGPoint(x: 400, y: 400))?.id == outer.id)
    }

    @Test func stateMachineEnforcesLifecycle() {
        var m = TaskStateMachine()
        let a = m.transition(to: .observing, atNs: 1)
        let b = m.transition(to: .planning, atNs: 2)
        let c = m.transition(to: .completed, atNs: 3)
        let d = m.transition(to: .executing, atNs: 4)
        #expect(a && b && c)
        #expect(!d, "terminal phases are final")
        #expect(!TaskStateMachine.allowed(from: .paused, to: .executing), "resume must re-observe first")
        #expect(TaskStateMachine.allowed(from: .executing, to: .cancelled))
    }
}

@Suite("Cancellation")
struct CancellationTests {
    @Test func stopInvalidatesOutstandingGenerations() throws {
        let a = CancellationAuthority()
        let g = a.grant()
        let gate = ExecutionGate(authority: a, generation: g)
        try gate.check()
        a.stop(reason: "user pressed stop")
        #expect(throws: CancelledError.self) { try gate.check() }
        // Re-granting creates a new generation; the old one stays invalid.
        let g2 = a.grant()
        #expect(g2 > g)
        #expect(!a.isValid(g))
        #expect(a.isValid(g2))
    }

    @Test func stoppedSessionCannotResume() {
        let a = CancellationAuthority()
        a.grant()
        a.stop(reason: "esc")
        #expect(a.resume() == nil)
        #expect(!a.isActive)
    }

    @Test func pauseAndResume() {
        let a = CancellationAuthority()
        let g = a.grant()
        a.pause(reason: "user moved the mouse")
        #expect(!a.isValid(g))
        let g2 = a.resume()
        #expect(g2 != nil && a.isActive)
    }

    @Test func stopDuringPauseOrResumeIsTerminal() {
        final class InterleavingClock: MonotonicClock {
            let hook = Mutex<(@Sendable () -> Void)?>(nil)
            func nowNs() -> UInt64 {
                let callback = hook.withLock { value in
                    defer { value = nil }
                    return value
                }
                callback?()
                return 1
            }
        }
        let clock = InterleavingClock()
        let authority = CancellationAuthority(clock: clock)
        authority.grant()
        clock.hook.withLock { $0 = { authority.stop(reason: "esc") } }
        authority.pause(reason: "input")
        #expect(authority.status == .stopped(reason: "esc"))
        authority.grant()
        authority.pause(reason: "input")
        clock.hook.withLock { $0 = { authority.stop(reason: "esc") } }
        #expect(authority.resume() == nil)
        #expect(authority.status == .stopped(reason: "esc"))
    }

    @Test func handlersFireSynchronously() {
        let a = CancellationAuthority()
        let fired = Mutex(false)
        _ = a.onChange { st, _ in if case .stopped = st { fired.withLock { $0 = true } } }
        a.grant()
        a.stop(reason: "x")
        #expect(fired.withLock { $0 })
    }
}

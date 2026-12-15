import Foundation
import Synchronization

public enum AuthorityState: Sendable, Hashable {
    case active
    case paused(reason: String)
    case stopped(reason: String)
}

public struct CancelledError: Error, Sendable, CustomStringConvertible {
    public var reason: String
    public var description: String { "cancelled: \(reason)" }
}

/// Process-wide source of truth for execution authority.
///
/// Every proposal carries the generation current when it was produced. Stop and pause bump the
/// generation, so any in-flight inference result, queued action or half-typed string tagged with an
/// older generation is rejected at the final execution gate. A stopped session never resumes
/// automatically: only `grant(...)`, called from an explicit user action, restores authority.
public final class CancellationAuthority: Sendable {
    private struct State {
        var generation: UInt64 = 1
        var status: AuthorityState = .stopped(reason: "not started")
        var lastStopNs: UInt64 = 0
        var handlers: [UUID: @Sendable (AuthorityState, UInt64) -> Void] = [:]
    }

    private let state = Mutex(State())
    private let clock: any MonotonicClock

    public init(clock: any MonotonicClock = SystemMonotonicClock()) { self.clock = clock }

    public var generation: UInt64 { state.withLock { $0.generation } }
    public var status: AuthorityState { state.withLock { $0.status } }
    public var isActive: Bool { state.withLock { $0.status == .active } }
    public var lastStopNs: UInt64 { state.withLock { $0.lastStopNs } }

    /// Grants execution authority for a new task (explicit user action). Returns the new generation.
    @discardableResult
    public func grant() -> UInt64 { transition(to: .active) }

    /// Emergency stop: revokes authority immediately. Idempotent.
    @discardableResult
    public func stop(reason: String) -> UInt64 { transition(to: .stopped(reason: reason)) }

    /// Pause (e.g. user moved the mouse). Bumps the generation so queued actions are discarded;
    /// resuming requires re-observation.
    @discardableResult
    public func pause(reason: String) -> UInt64 {
        transition(to: .paused(reason: reason), onlyIf: {
            if case .stopped = $0 { return false }
            return true
        }) ?? generation
    }

    /// A concurrent stop must win even if the UI already started a resume.
    @discardableResult
    public func resume() -> UInt64? {
        transition(to: .active, onlyIf: {
            if case .paused = $0 { return true }
            return false
        })
    }

    private func transition(to s: AuthorityState) -> UInt64 {
        transition(to: s, onlyIf: { _ in true })!
    }

    private func transition(to s: AuthorityState, onlyIf allowed: (AuthorityState) -> Bool) -> UInt64? {
        let now = clock.nowNs()
        typealias Handler = @Sendable (AuthorityState, UInt64) -> Void
        let result: (UInt64, [Handler])? = state.withLock { st in
            guard allowed(st.status) else { return nil }
            st.generation &+= 1
            st.status = s
            if case .stopped = s { st.lastStopNs = now }
            if case .paused = s { st.lastStopNs = now }
            return (st.generation, Array(st.handlers.values))
        }
        guard let (gen, handlers) = result else { return nil }
        for h in handlers { h(s, gen) }
        return gen
    }

    /// Final gate, called immediately before each primitive input event.
    public func check(_ generation: UInt64) throws {
        let (ok, st) = state.withLock { ($0.generation == generation && $0.status == .active, $0.status) }
        if !ok {
            switch st {
            case .stopped(let r): throw CancelledError(reason: r)
            case .paused(let r): throw CancelledError(reason: "paused: \(r)")
            case .active: throw CancelledError(reason: "superseded generation \(generation)")
            }
        }
    }

    public func isValid(_ generation: UInt64) -> Bool { (try? check(generation)) != nil }

    /// Observe authority changes (stop propagation to Swift tasks, UI, overlays).
    @discardableResult
    public func onChange(_ handler: @escaping @Sendable (AuthorityState, UInt64) -> Void) -> UUID {
        let id = UUID()
        state.withLock { $0.handlers[id] = handler }
        return id
    }

    public func removeHandler(_ id: UUID) { state.withLock { _ = $0.handlers.removeValue(forKey: id) } }
}

/// Per-execution gate handed to action backends; backends must call `check()` before every
/// primitive event (each mouse event, each typed chunk, each key).
public struct ExecutionGate: Sendable {
    public let authority: CancellationAuthority
    public let generation: UInt64

    public init(authority: CancellationAuthority, generation: UInt64) {
        self.authority = authority
        self.generation = generation
    }

    public func check() throws { try authority.check(generation) }
}

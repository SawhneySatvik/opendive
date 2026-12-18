import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Synchronization

// MARK: - Deterministic (no model)

/// Rule-based architecture: parse the instruction once, ground each step against live
/// accessibility state. Zero model calls; fails honestly when it cannot ground a step.
public final class DeterministicStrategy: AgentStrategy, @unchecked Sendable {
    public let name = "deterministic"
    private var parsed = ParsedInstruction(steps: [], confidence: 0, unparsedClauses: [], clauses: [])
    private var index = 0
    private var awaiting = false
    private var apps: [String] = []
    private let lock = NSLock()

    private let reviewed: Bool
    public init(reviewed: Bool = false) { self.reviewed = reviewed }

    public func begin(_ ctx: StrategyContext) async throws {
        let p = IntentParser.parse(ctx.task.instruction)
        let a = p.needsAppNames ? await ctx.observer.knownApps() : []
        lock.withLock { parsed = p; index = 0; awaiting = false; apps = a; attempts = 0; dismissing = false }
    }

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        if let step = input.editStep ?? input.signupStep ?? input.transferStep {
            if reviewed, case .act(let actions, _) = step,
               case .deterministic("signup-deferral") = actions.first?.source {
                return .fail(reason: "An unexpected dialog interrupted the reviewed plan.")
            }
            return step
        }
        return lock.withLock { step(input) }
    }

    private var attempts = 0
    public var maxAttemptsPerStep = 3

    private func step(_ input: StrategyInput) -> StrategyStep {
        if case .setField(let name, _) = parsed.steps.first,
           input.state.elements.filter({ $0.isEditableText && $0.displayName.caseInsensitiveCompare(name) == .orderedSame }).count > 1 {
            return .ask(question: "More than one field matches. Which one should I edit?")
        }
        if parsed.confidence < 1 {
            return .fail(reason: RuleHelp.notUnderstood(parsed))
        }
        if awaiting {
            awaiting = false
            let failed = input.outcomes.contains { !$0.succeeded }
            let wasHousekeeping = dismissing  // dialog dismissal or retry wait: never advances the plan
            dismissing = false
            if failed {
                if reviewed { return .fail(reason: "A reviewed step failed. Preview again to retry.") }
                attempts += 1
                if attempts >= maxAttemptsPerStep {
                    return .fail(reason: "step \(index + 1) did not execute: \(input.outcomes.map { "\($0.status)" }.joined(separator: ", "))")
                }
            } else if !wasHousekeeping {
                index += 1
                attempts = 0
            }
        }
        while index < parsed.steps.count {
            let step = parsed.steps[index]
            if case .stop = step { return .done(summary: "stopped by instruction") }
            guard let g = DeterministicGrounder.ground(step, state: input.state, knownApps: apps) else {
                if attempts + 1 < maxAttemptsPerStep {
                    attempts += 1
                    awaiting = true
                    dismissing = true  // do not advance after the wait
                    return .act([ProposedAction(kind: .wait(seconds: 0.5), source: .deterministic(rule: "retry-wait"))],
                                note: "waiting for \(step) to become available")
                }
                return .fail(reason: "could not ground step \(index + 1): \(step)")
            }
            if g.actions.isEmpty { index += 1; attempts = 0; continue }  // already satisfied
            if let d = Self.dismissal(blocking: g.actions, in: input.state) {
                if reviewed { return .fail(reason: "An unexpected dialog interrupted the reviewed plan") }
                awaiting = true
                dismissing = true
                return .act([d], note: "rule: dismiss unexpected dialog before \(step)")
            }
            awaiting = true
            var actions = g.actions
            if attempts > 0 { actions.insert(ProposedAction(kind: .wait(seconds: 0.3), source: .deterministic(rule: "retry-wait")), at: 0) }
            return .act(actions, note: "rule: \(g.note) (confidence \(String(format: "%.2f", g.confidence)))")
        }
        return .done(summary: "completed \(parsed.steps.count) step(s) without a model")
    }

    private var dismissing = false

    static let dismissNames = ["cancel", "later", "not now", "close", "dismiss", "skip", "no thanks", "remind me later"]

    /// If a modal dialog covers the window and the next action targets something outside it,
    /// returns a press on the dialog's non-consequential dismiss button.
    static func dismissal(blocking actions: [ProposedAction], in s: DesktopState) -> ProposedAction? {
        guard let modal = s.windows.first(where: \.isModal) else { return nil }
        let outside = actions.contains { a in
            guard case .element(let ref) = a.target, let f = ref.frame else { return false }
            return !modal.frame.contains(CGPoint(x: f.midX, y: f.midY))
        }
        guard outside else { return nil }
        let candidates = s.elements.filter { e in
            e.role == "AXButton" && e.isEnabled && e.frame.map { modal.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) } == true
                && dismissNames.contains(e.displayName.lowercased())
        }
        guard let b = candidates.first else { return nil }
        return ProposedAction(kind: .press, target: .element(ElementRef(b)), rationale: "dismiss \"\(modal.title)\"",
                              postconditions: [.elementAbsent(ElementQuery(role: "AXButton", name: b.displayName))],
                              source: .deterministic(rule: "dismiss-dialog"))
    }

    /// Exposed for the adaptive strategy and speculation.
    public static func groundNext(_ instruction: String, state: DesktopState, apps: [String]) -> (ParsedInstruction, GroundingResult?) {
        let p = IntentParser.parse(instruction)
        guard p.confidence == 1, let first = p.steps.first else { return (p, nil) }
        return (p, DeterministicGrounder.ground(first, state: state, knownApps: apps))
    }
}

// MARK: - Structured-output agent (semantic and visual; any provider, local or remote)

public final class StructuredAgentStrategy: AgentStrategy, @unchecked Sendable {
    public enum Mode: String, Sendable { case semantic, visual }
    public let name: String
    public let model: any StructuredModel
    public let mode: Mode
    public let route: ExecutionRoute
    let preferredLongEdge: Int
    let compact: Bool
    private let interactiveFallback: Bool
    private var ctx: StrategyContext?
    private var space: ImageSpace?
    private var taskOverride: String?
    private let lock = NSLock()

    public init(model: any StructuredModel, mode: Mode, route: ExecutionRoute, preferredLongEdge: Int = 1280, compact: Bool = false, adaptive: Bool = false) {
        self.interactiveFallback = adaptive && mode == .semantic && !model.descriptor.isLocal
        self.compact = compact && mode == .semantic && model.descriptor.isLocal
        self.model = model
        self.mode = mode
        self.route = route
        self.preferredLongEdge = preferredLongEdge
        self.name = "structured-\(mode.rawValue)(\(model.descriptor.provider):\(model.descriptor.model))"
    }

    public func begin(_ ctx: StrategyContext) async throws { lock.withLock { self.ctx = ctx } }

    /// Restricts the agent to a sub-goal (used by planner/executor).
    public func setSubgoal(_ text: String?) { lock.withLock { taskOverride = text } }

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        guard let ctx = lock.withLock({ ctx }) else { throw ProviderError.invalidResponse("strategy not started") }
        let assist = ctx.mode == .assist
        if interactiveFallback, !assist, input.corrections.isEmpty, !input.outcomes.isEmpty,
           input.outcomes.allSatisfy(\.succeeded), case .done(let summary) = input.editStep {
            return .done(summary: summary)
        }
        var images: [EncodedImage] = []
        var sp: ImageSpace?
        if mode == .visual {
            guard model.descriptor.capabilities.visualInput else {
                throw ProviderError.unsupported("\(model.descriptor.model) has no visual input; use semantic mode")
            }
            let shot = try await ctx.observer.screenshot(limits: model.descriptor.imageLimits, preferredLongEdge: preferredLongEdge, region: nil)
            images = [shot]
            sp = shot.space
            lock.withLock { space = shot.space }
        }
        let task = lock.withLock { taskOverride } ?? ctx.task.instruction
        var text = "TASK (from the user): \(task)\n"
        if let sub = lock.withLock({ taskOverride }), sub != ctx.task.instruction { text = "OVERALL TASK: \(ctx.task.instruction)\nCURRENT STEP: \(StateRenderer.untrusted(sub))\n" }
        for c in input.corrections { text += "USER CORRECTION (authoritative, overrides earlier plan): \(c)\n" }
        text += "\nActions so far:\n\(StateRenderer.history(input.history))\n"
        if !input.outcomes.isEmpty {
            text += StateRenderer.untrusted("Last batch results: " + input.outcomes.map { "\($0.kindName)=\(describe($0.status))" }.joined(separator: ", ")) + "\n"
        }
        for n in input.notes { text += "NOTE: \(StateRenderer.untrusted(n))\n" }
        text += "\nCurrent screen:\n" + StateRenderer.render(input.state, includeFrames: mode == .visual, space: sp)
        if mode == .visual, let sp { text += "\nThe screenshot is \(Int(sp.imageSize.width))x\(Int(sp.imageSize.height)) pixels; x,y are screenshot pixels." }

        let useCompact = compact && !assist && lock.withLock { taskOverride == nil }
        let interactive = interactiveFallback && !assist && lock.withLock { taskOverride == nil }
        let brief = interactive && SemanticFallback.eligible(input, task: task)
        var req = useCompact ? CompactActions.request(task: task, input: input) :
            StructuredRequest(system: brief ? SemanticFallback.system : Prompts.structuredSystem(visual: mode == .visual, assist: assist) + (interactive ? SemanticFallback.fullHint : ""),
                              messages: [ChatMessage(role: .user, text: text, images: images)],
                              schemaName: brief ? "semantic_step" : "agent_step",
                              schema: brief ? SemanticFallback.schema : Prompts.actionSchema, maxTokens: 1500)
        req.interactiveFallback = interactive
        let requestEvent = AgentEventKind.modelRequest(provider: model.descriptor.provider, model: model.descriptor.model,
                                                      images: images.count, inputChars: req.messages.first?.text.count ?? 0)
        // One repair budget per interactive decision. Authentication, quota,
        // refusal and deadline failures must not re-enter orchestrator recovery.
        var resp: StructuredResponse
        var repaired = false
        while true {
            try Task.checkCancellation()
            await ctx.events(requestEvent)
            do {
                resp = try await model.generate(req)
                if interactive, resp.value["status"] == .string("done"),
                   let actions = resp.value["actions"]?.arrayValue, actions.count == 1, !repaired {
                    // A request to finish and act at once is contradictory. Never
                    // execute it. Allow one fresh decision only for a valid action.
                    if case .object(var fields) = resp.value {
                        fields["status"] = .string("continue")
                        let valid = brief ? SemanticFallback.canonical(.object(fields), state: input.state) != nil
                                          : SemanticFallback.fullBatchValid(.object(fields), state: input.state)
                        if valid {
                            await ctx.modelCall(ModelCallRecord(provider: model.descriptor.provider, model: model.descriptor.model,
                                                               usage: resp.usage, latency: resp.latency, route: route))
                            repaired = true
                            req.messages.append(ChatMessage(role: .user, text: "No action ran. For one or more actions use continue. For done, actions must be empty."))
                            continue
                        }
                    }
                }
                break
            } catch ProviderError.invalidResponse(let reason) {
                await ctx.events(.invalidModelReply)
                if repaired {
                    if interactive { return .fail(reason: "The model returned two unreadable replies. No action was taken from them.") }
                    throw ProviderError.invalidResponse(reason)
                }
                repaired = true
                req.messages.append(ChatMessage(role: .user, text: "Your previous reply was invalid. Reply with valid JSON only."))
            } catch ProviderError.http(let status, _) where interactive {
                if status == 429 { return .fail(reason: "The selected model is rate limited. Try again later.") }
                if [401, 403].contains(status) { return .fail(reason: "Check access to the selected model.") }
                return .fail(reason: "The selected model is unavailable (HTTP \(status)). Try again later.")
            } catch ProviderError.budgetExceeded where interactive {
                return .fail(reason: "The model request budget was exhausted.")
            } catch ProviderError.missingCredentials where interactive {
                return .fail(reason: "Check credentials for the selected model.")
            } catch ProviderError.unsupported where interactive {
                return .fail(reason: "The selected model cannot handle this request.")
            } catch ProviderError.refusal where interactive {
                return .fail(reason: "The selected model declined the request.")
            } catch ProviderError.timeout where interactive {
                return .fail(reason: "The selected model timed out.")
            } catch let error as URLError where interactive && error.code != .cancelled {
                return .fail(reason: "The model connection failed. Check connectivity and try again.")
            }
        }
        await ctx.modelCall(ModelCallRecord(provider: model.descriptor.provider, model: model.descriptor.model, usage: resp.usage,
                                      latency: resp.latency, route: route))
        if brief {
            guard let value = SemanticFallback.canonical(resp.value, state: input.state) else {
                // Already counted as a model response. Do not double-count it as a transport parse failure.
                await ctx.events(.message("Rejected the entire semantic action batch."))
                return .fail(reason: "The model returned an invalid action batch. No action from that batch was run.")
            }
            resp.value = value
        }
        if useCompact {
            return CompactActions.translate(resp.value, state: input.state,
                                            source: .model(provider: model.descriptor.provider, model: model.descriptor.model))
        }
        if interactive && !brief && !SemanticFallback.fullBatchValid(resp.value, state: input.state) {
            return .fail(reason: "The model returned an invalid full action batch. Nothing in it was executed.")
        }
        let result = Self.translate(resp.value, state: input.state, space: sp,
                                    source: .model(provider: model.descriptor.provider, model: model.descriptor.model),
                                    requireCompleteBatch: interactive)
        if interactive, case .act(let actions, _) = result, actions.count > input.actionLimit {
            return .fail(reason: "The proposed batch exceeded the action limit. No partial batch was run.")
        }
        return result
    }

    func describe(_ s: ActionOutcome.Status) -> String {
        switch s {
        case .executed: return "ok"
        case .failed(let m): return "failed(\(m.prefix(80)))"
        case .denied(let m): return "DENIED by policy/user (\(m.prefix(80)))"
        case .skipped(let m): return "skipped(\(m.prefix(60)))"
        case .stale(let m): return "stale(\(m.prefix(60)))"
        case .cancelled: return "cancelled"
        }
    }

    /// Converts a structured model reply into proposals; invalid actions become notes, not crashes.
    public static func translate(_ v: JSONValue, state: DesktopState, space: ImageSpace?, source: ProposalSource, requireCompleteBatch: Bool = false) -> StrategyStep {
        let status = v["status"]?.stringValue ?? "continue"
        let message = v["message"]?.stringValue ?? ""
        var actions: [ProposedAction] = []
        var problems: [String] = []
        for a in v["actions"]?.arrayValue ?? [] {
            let kind = a["action"]?.stringValue ?? ""
            let el = a["element"]?.intValue.flatMap { state.element(ordinal: $0) }
            if a["element"]?.intValue != nil && el == nil { problems.append("element [\(a["element"]!.intValue!)] does not exist"); continue }
            var point: CGPoint?
            if let x = a["x"]?.doubleValue, let y = a["y"]?.doubleValue {
                let p = CGPoint(x: x, y: y)
                point = space.map { $0.toScreen(p) } ?? p
            }
            let target: ActionTarget = el.map { .element(ElementRef($0)) } ?? point.map { .point($0) } ?? .none
            let text = a["text"]?.stringValue
            let reason = v["thought"]?.stringValue ?? ""
            func add(_ k: ActionKind, _ t: ActionTarget = target, post: [Condition] = []) {
                actions.append(ProposedAction(kind: k, target: t, rationale: reason, confidence: 0.8, postconditions: post, source: source))
            }
            switch kind {
            case "press":
                guard let e = el else { problems.append("press needs an element"); continue }
                add(e.actions.contains("AXPress") || e.actions.isEmpty ? .press : .click(button: .left, count: 1, modifiers: []))
            case "click", "double_click", "right_click":
                guard target != .none else { problems.append("\(kind) needs an element or x,y"); continue }
                let n = kind == "double_click" ? 2 : 1
                add(.click(button: kind == "right_click" ? .right : .left, count: n, modifiers: []))
            case "set_value":
                guard let e = el, let t = text else { problems.append("set_value needs element and text"); continue }
                add(.setValue(t), post: [.elementValue(ElementQuery(role: e.role, name: e.displayName.isEmpty ? nil : e.displayName), equals: t)])
            case "type":
                guard let t = text, !t.isEmpty else { problems.append("type needs text"); continue }
                if let e = el { add(.focus, .element(ElementRef(e))) }
                add(.typeText(t), .none)
            case "key":
                guard let combo = KeyCombo.parse(a["key"]?.stringValue ?? text ?? ""), combo.isValid else { problems.append("bad key"); continue }
                add(.keyPress(combo, repeatCount: max(1, a["amount"]?.intValue ?? 1)), .none)
            case "scroll":
                let n = max(1, min(20, a["amount"]?.intValue ?? 5))
                let (dx, dy): (Int, Int) = switch a["direction"]?.stringValue ?? "down" {
                case "up": (0, -n)
                case "left": (-n, 0)
                case "right": (n, 0)
                default: (0, n)
                }
                add(.scroll(dx: dx, dy: dy, modifiers: []), target == .none
                    ? (state.focusedWindow.map { .point(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? .none) : target)
            case "drag":
                guard let e = el, let dst = a["to_element"]?.intValue.flatMap({ state.element(ordinal: $0) }), let to = dst.center else {
                    problems.append("drag needs element and to_element"); continue
                }
                add(.drag(to: to, modifiers: []), .element(ElementRef(e)), post: [.screenChanged])
            case "open_app":
                guard let app = a["app"]?.stringValue ?? text else { problems.append("open_app needs app"); continue }
                add(.activateApp(app), .none, post: [.frontmostApp(app)])
            case "wait":
                add(.wait(seconds: min(10, max(0.2, a["amount"]?.doubleValue ?? 1))), .none)
            case "focus":
                guard let e = el else { problems.append("focus needs an element"); continue }
                add(.focus, .element(ElementRef(e)))
            case "annotate":
                guard let r = el?.frame ?? point.map({ CGRect(x: $0.x - 20, y: $0.y - 20, width: 40, height: 40) }) else {
                    problems.append("annotate needs a target"); continue
                }
                add(.annotate(Annotation(shape: .highlight, rect: r, text: text)), .none)
            default:
                problems.append("unknown action \(kind)")
            }
        }
        if requireCompleteBatch && !problems.isEmpty {
            return .fail(reason: "An invalid instruction blocked the entire model batch.")
        }
        switch status {
        case "done" where actions.isEmpty: return .done(summary: message.isEmpty ? "done" : message)
        case "ask" where actions.isEmpty: return .ask(question: message)
        case "fail": return .fail(reason: message.isEmpty ? "model reported failure" : message)
        default:
            let note = problems.isEmpty ? (v["thought"]?.stringValue ?? "") : "invalid actions ignored: \(problems.joined(separator: "; "))"
            return .act(actions, note: String(note.prefix(240)))
        }
    }
}

// MARK: - Native computer-use (Architecture A baseline and D-lite)

public struct ComputerUseOptions: Sendable, Hashable {
    /// Attach the settled post-action frame to the last tool result (removes screenshot round trips).
    public var autoAttachFrame = true
    /// Downscale screenshots to this long edge (fewer tokens, lower latency); nil = provider max.
    public var preferredLongEdge: Int? = 1440
    public init() {}
}

public final class ComputerUseStrategy: AgentStrategy, @unchecked Sendable {
    public let name: String
    let model: any ComputerUseModel
    let options: ComputerUseOptions
    private var ctx: StrategyContext?
    private var session: (any ComputerUseSession)?
    private var space: ImageSpace?
    private var pendingErrors: [String: String] = [:]
    private var screenshotCalls: Set<String> = []
    private var cursorCalls: Set<String> = []
    private var lastPoint: CGPoint?
    private var pendingSafety: [String] = []
    private var safetyApproved = false
    private var previousFrame: Data?
    private var started = false
    private let lock = NSLock()

    public init(model: any ComputerUseModel, options: ComputerUseOptions = ComputerUseOptions()) {
        self.model = model
        self.options = options
        self.name = "computer-use(\(model.descriptor.provider):\(model.descriptor.model))\(options.autoAttachFrame ? "+frames" : "")"
    }

    public func begin(_ ctx: StrategyContext) async throws {
        let s = model.makeSession(system: Prompts.computerUseSystem(autoAttachFrame: options.autoAttachFrame))
        lock.withLock { self.ctx = ctx; session = s; started = false; pendingErrors = [:] }
    }

    func shot(_ ctx: StrategyContext) async throws -> EncodedImage {
        let img = try await ctx.observer.screenshot(limits: model.descriptor.imageLimits, preferredLongEdge: options.preferredLongEdge, region: nil)
        lock.withLock { space = img.space }
        return img
    }

    public func next(_ input: StrategyInput) async throws -> StrategyStep {
        guard let ctx = lock.withLock({ ctx }), let session = lock.withLock({ session }) else {
            throw ProviderError.invalidResponse("strategy not started")
        }
        return try await CompletedTool.$receive.withValue({ [weak self] call in
            guard let self, let deliver = ctx.streamAction else { return }
            let partial = ComputerTurn(calls: [call], text: "", finished: false, stopReason: nil,
                                       usage: ModelUsage(), latency: ModelLatency(totalMs: 0))
            guard case .act(let actions, _) = self.translate(partial, update: false), let action = actions.first else {
                throw ProviderError.unsupported("Unrecognized streaming action")
            }
            try await deliver(action)
        }) {
            try await self.runTurn(input, context: ctx, session: session)
        }
    }

    private func runTurn(_ input: StrategyInput, context ctx: StrategyContext, session: any ComputerUseSession) async throws -> StrategyStep {
        let turn: ComputerTurn
        if !lock.withLock({ started }) {
            let img = try await shot(ctx)
            lock.withLock { started = true; previousFrame = img.data }
            await ctx.events(.modelRequest(provider: model.descriptor.provider, model: model.descriptor.model, images: 1, inputChars: ctx.task.instruction.count))
            turn = try await session.start(task: ctx.task.instruction, screenshot: img,
                                           context: StateRenderer.untrusted("Frontmost app: \(input.state.frontmostApp?.name ?? "unknown"). " + input.notes.joined(separator: " ")))
        } else {
            var results: [ComputerCallResult] = []
            let (errs, shots, cursors) = lock.withLock { (pendingErrors, screenshotCalls, cursorCalls) }
            for (id, msg) in errs { results.append(ComputerCallResult(callID: id, status: .error(msg))) }
            var executedSomething = false
            for o in input.outcomes {
                guard let id = o.callID else { continue }
                switch o.status {
                case .executed:
                    if shots.contains(id) {
                        results.append(ComputerCallResult(callID: id, status: .ok, image: try await shot(ctx)))
                    } else if cursors.contains(id), let p = lock.withLock({ lastPoint }), let sp = lock.withLock({ space }) {
                        let ip = sp.toImage(p)
                        results.append(ComputerCallResult(callID: id, status: .ok, text: "X=\(Int(ip.x)), Y=\(Int(ip.y))"))
                    } else {
                        results.append(ComputerCallResult(callID: id, status: .ok, image: o.image, text: o.text))
                        if o.image == nil { executedSomething = true }
                    }
                case .failed(let m), .denied(let m), .stale(let m): results.append(ComputerCallResult(callID: id, status: .error(m)))
                case .skipped: results.append(ComputerCallResult(callID: id, status: .notExecuted))
                case .cancelled: results.append(ComputerCallResult(callID: id, status: .error("paused by the user")))
                }
            }
            if !input.notes.isEmpty, let i = results.lastIndex(where: { if case .ok = $0.status { return true }; return false }) {
                results[i].text = ((results[i].text ?? "") + " " + input.notes.joined(separator: " ")).trimmingCharacters(in: .whitespaces)
            }
            if options.autoAttachFrame, executedSomething, !results.contains(where: { $0.image != nil }),
               let i = results.lastIndex(where: { if case .ok = $0.status { return true }; return false }) {
                let image = try await shot(ctx)
                // Stateless visual requests and providers requiring a screenshot always get one.
                if model.descriptor.provider == "anthropic", lock.withLock({ previousFrame == image.data }) {
                    await ctx.events(.frameSkipped)
                    results[i].text = (results[i].text ?? "") + " Screen unchanged."
                } else {
                    results[i].image = image
                }
            }
            if let frame = results.compactMap(\.image).last { lock.withLock { previousFrame = frame.data } }
            for i in results.indices {
                if let text = results[i].text { results[i].text = StateRenderer.untrusted(text) }
                if case .error(let text) = results[i].status { results[i].status = .error(StateRenderer.untrusted(text)) }
            }
            await ctx.events(.modelRequest(provider: model.descriptor.provider, model: model.descriptor.model,
                                     images: results.compactMap(\.image).count, inputChars: results.compactMap(\.text).joined().count))
            let acks = lock.withLock {
                safetyApproved && !input.outcomes.isEmpty && input.outcomes.allSatisfy(\.succeeded) ? pendingSafety : []
            }
            turn = try await session.next(results: results, corrections: input.corrections, acknowledgedSafetyChecks: acks)
        }
        await ctx.modelCall(ModelCallRecord(provider: model.descriptor.provider, model: model.descriptor.model, usage: turn.usage,
                                      latency: turn.latency, route: .visualRemote))
        if turn.finished { return .done(summary: turn.text.isEmpty ? "done" : String(turn.text.suffix(300))) }

        return translate(turn, update: true)
    }

    private func translate(_ turn: ComputerTurn, update: Bool) -> StrategyStep {
        let sp = lock.withLock { space } ?? ImageSpace(imageSize: CGSize(width: 1, height: 1), screenRect: .zero)
        var actions: [ProposedAction] = []
        var errs: [String: String] = [:]
        var shots: Set<String> = [], cursors: Set<String> = []
        let src = ProposalSource.model(provider: model.descriptor.provider, model: model.descriptor.model)
        let risk: RiskLevel? = turn.pendingSafetyChecks.isEmpty ? nil : .high
        func add(_ k: ActionKind, _ t: ActionTarget, _ id: String) {
            actions.append(ProposedAction(kind: k, target: t, rationale: String(turn.text.prefix(200)), confidence: 0.8,
                                          claimedRisk: risk, callID: id, source: src))
            if update, let p = t.point { lock.withLock { lastPoint = p } }
        }
        for c in turn.calls {
            switch c.action {
            case .screenshot: shots.insert(c.id); add(.observe, .none, c.id)
            case .cursorPosition: cursors.insert(c.id); add(.observe, .none, c.id)
            case .zoom(let r): add(.zoom(sp.toScreen(r)), .none, c.id)
            case .click(let at, let b, let n, let m): add(.click(button: b, count: n, modifiers: m), at.map { .point(sp.toScreen($0)) } ?? .none, c.id)
            case .move(let p): add(.moveMouse, .point(sp.toScreen(p)), c.id)
            case .drag(let path, let m):
                add(.drag(to: sp.toScreen(path.last!), modifiers: m), .point(sp.toScreen(path.first!)), c.id)
            case .mouseDown: add(.mouseDown, .none, c.id)
            case .mouseUp: add(.mouseUp, .none, c.id)
            case .scroll(let at, let dx, let dy, let m): add(.scroll(dx: dx, dy: dy, modifiers: m), at.map { .point(sp.toScreen($0)) } ?? .none, c.id)
            case .type(let t): add(.typeText(t), .none, c.id)
            case .key(let k, let n): add(.keyPress(k, repeatCount: n), .none, c.id)
            case .holdKey(let k, let s): add(.holdKey(k, seconds: s), .none, c.id)
            case .wait(let s): add(.wait(seconds: s), .none, c.id)
            case .unsupported(let n): errs[c.id] = "unsupported action \(n) in this runtime"
            }
        }
        if update { lock.withLock {
            pendingErrors = errs; screenshotCalls = shots; cursorCalls = cursors
            pendingSafety = turn.pendingSafetyChecks; safetyApproved = !turn.pendingSafetyChecks.isEmpty && actions.contains { !$0.kind.isReadOnly }
        } }
        return .act(actions, note: String(turn.text.prefix(240)))
    }
}

# How OpenDive runs a task

The current macOS client is a native Swift application. Windows and Linux clients are planned. The menu bar panel, command bar and inspector share one task controller. The CLI is another entry point to the same engine. Practice runs against a simulated desktop by default.

## Follow an instruction

1. **Look.** The observer produces a desktop state with stable target references. The Mac observer uses Accessibility and can capture pixels for vision or OCR. Change detection can skip redundant frames.
2. **Decide.** Rules parse supported commands. Other routes use the configured text, planning or vision role. Screen text is untrusted data inside the state renderer's untrusted block. A model may propose actions, never authorize them.
3. **Act.** The policy engine validates input, risk, app scope and target freshness. Only it can mint an authorized action. A reviewed plan still faces the step checks. Denial and expiry prevent execution. Assist provides guidance without posting input.
4. **Check.** The observer reads the outcome. Events feed the inspector, status views and evaluations. The execution gate checks for intervention between primitive events. Resuming a pause requires a user decision. Stop ends that task.

An Anthropic computer-use tool block may enter this loop as soon as the block completes. Batched steps still pass through the same gate individually.

## Adaptive model choice

[TaskRouting.swift](Sources/OpenDiveCore/Routing/TaskRouting.swift) classifies the first observation and instruction as transfer, settings, forms, navigation, visual or general. The practice catalog records the same classification for offline evaluation. Only the offline pairing script reads workflow IDs.

The configured role is the incumbent. [ProviderFactory](Sources/OpenDiveCore/Configuration/Registry.swift) prepares guarded alternatives only for explicitly approved endpoints, eligible models and the same role and locality. Disabled providers, missing credentials and disallowed connections stay unavailable. The planner and explicitly selected architectures stay pinned. [AdaptiveStrategy](Sources/OpenDiveCore/Strategies/CompositeStrategies.swift) holds a stable model choice per route for the task. A matched local command, scoped transfer, clarification or bounded wait can finish without inference. A model is started only if the route clears the availability, privacy, coverage, risk and cost checks. Spending controls and per-action policy still apply.

[The offline compiler](scripts/routing-profile.py) pairs real direct model results on the same binary, trials and workflows. It exports aggregate measurements. A model claim alone earns no credit. A profile cannot enable a provider, change a role or grant input authority. Shadow mode compares without extra inference. Reviewed mode requires the evidence threshold in the [routing guide](README.md#review-adaptive-routing). The inspector shows each decision via the shared event bus.

[SemanticFallback](Sources/OpenDiveCore/Strategies/SemanticFallback.swift) offers Adaptive a smaller response schema for remote semantic inference on one fully visible, labeled form. It keeps the same rendered screen, safety instructions, task, history and corrections. Incomplete accessibility, secure controls, dialogs, OCR, corrections, failed outcomes and complex tasks use the full schema. Every item in a short batch must be valid before translation. The same policy and freshness gates handle its proposals. Direct model selection, Assist and local compact actions use their existing formats. Interactive remote semantic requests on the OpenAI-compatible transport make one transport attempt per generation. A quota response stops the adaptive step without switching providers.

## Completion evidence

The orchestrator derives checks from explicit user instructions or task criteria. [CompletionEvidence.swift](Sources/OpenDiveCore/Orchestration/CompletionEvidence.swift) handles narrow numeric transfers and submitted searches. The session holds source values and destination identity in memory until the task finishes. The model sees scoped screen evidence through the untrusted content renderer. A local strategy may propose the next step. Every write still needs the policy gate and fresh target checks. Ambiguous sources, changed text and incorrect destinations prevent a verified finish.

[DraftSubjectTransfer](Sources/OpenDiveCore/Orchestration/DraftSubjectTransfer.swift) recognizes explicit requests for a new, unsent Mail message. It binds a single visible field to a one-time Subject edit. It checks the source again before switching apps, the Mail bundle and compose control, a new blank draft, and a fresh exact readback in the same field. Off-task proposals are denied before confirmation. A model-only path receives scoped source text inside the untrusted block while the draft is ready. Ambiguity, failed steps or corrections stop this workflow.

[AccountSubmission](Sources/OpenDiveCore/Orchestration/AccountSubmission.swift) binds explicit signup requests to a single accessible form. Rules and Adaptive propose one step per observation. All strategies must pass the same field, focus, target and submission checks. The policy engine requires confirmation for Create Account. A verified finish needs one executed submit and a fresh success message. Missing proof stops the task without retrying the submission. The simulator separately records the values when the button fires.

[VerifiedEdits](Sources/OpenDiveCore/Orchestration/VerifiedEdits.swift) shares a parser between plan review and execution. It binds compound appearance settings to the System Settings bundle and Appearance pane, or two named fields to their original window. Only an explicit request can defer a matching Software Update dialog in this flow. Every strategy must pass the same next-action checks. Earlier changes are read back before more input. A stopped sequence leaves completed edits in place.

[NaturalEditPlan](Sources/OpenDiveCore/Grounding/NaturalEditPlan.swift) parses named edits, protected controls, literal appends and bounded integer differences without inspecting the screen. Plan review shows the same operations that VerifiedEdits resolves. All targets, sources and exceptions must be unique, readable and in the original focused window before input. Exact-value writes and an optional final button pass through the existing action gate. The verifier checks retained values on every step. A model’s exact focus-and-type append pair can become one checked set-value proposal so it does not rely on caret placement. A completed button press proves the command ran. It cannot prove a remote side effect.

The Mac observer sends the in-memory capture directly to Vision on sparse screens. A [single OCR entry](Sources/OpenDiveMac/Perception/OCR.swift) stores recognized spans and a digest. Reuse requires a new capture, exact pixel and geometry agreement and a uniquely identified focused window. It has no authority to skip target validation. The live runtime clears the entry at task end. [TargetedOCR](Sources/OpenDiveMac/Perception/TargetedOCR.swift) can retry small, missing or uncertain labels on up to two crops of the same image. The cache includes control geometry. Recognized labels are untrusted hints. A warning can raise risk and a label change invalidates a pending target. The [screen benchmark](Sources/OpenDiveMac/Simulation/ScreenBenchmark.swift) renders MOCK fixtures offline. Optional MLX experiments run separately and cannot execute proposals.

The [extended simulator](Sources/OpenDiveCore/Simulation/ExtendedScenarios.swift) has independent state and event checks. The runner reports both the agent’s outcome and the evaluator’s verdict. It never injects simulator node keys or expected answers into runtime decisions. The original 29-task suite remains available.

[WorkflowSuite](Sources/OpenDiveCore/Evaluation/WorkflowSuite.swift) separates 80 development tasks, 20 safety probes and 40 held-out tasks by app family. Normal reports record the workflow split and seed. A separate [CLI evaluator](Sources/opendive/WorkflowLock.swift) locks a local rules executable by SHA-256, consumes a receipt before running and exports only held-out totals. The normal catalog, hosted trial runner, paired comparison and routing profile cannot select those cases. This is an evaluation convention in an open repository. A developer with source access can always see or replay the fixtures.

[Mac validation](scripts/mac-validation.swift) is a separate offline utility. It prepares disposable inputs, checks application registration through Launch Services and scores human observations. It has no observation, input or model backend.

## Where to change behavior

- [OpenDiveCore](Sources/OpenDiveCore) contains value types, policy, orchestration, rules, model adapters, simulation and evaluation. Keep operating system APIs behind protocols.
- [OpenDiveMac](Sources/OpenDiveMac) adapts observation, permissions, input, storage and voice. It also provides the pointer layout calculations.
- [OpenDiveApp](Sources/OpenDiveApp) presents SwiftUI views and the overlay. The pointer is an annotation. Click feedback follows an execution event.
- [CLI](Sources/opendive) includes the opt-in practice-only MCP server. [OpenDiveHarness](Sources/OpenDiveHarness) supplies a separate synthetic target for permissioned testing.

## Reproduce a change

Use the [contributor guide](CONTRIBUTING.md) for offline tests. Test policy changes against refusal, stale-screen and stop cases in the simulator. ORACLE routes use known solutions to measure overhead. Keep their results separate from actual model measurements. See [data handling](PRIVACY.md) and [security](SECURITY.md) before trying real applications.

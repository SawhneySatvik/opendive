# AGENTS.md: working in the OpenDive repository

Guidance for coding agents and contributors. Read the [architecture overview](ARCHITECTURE.md) first.

## Build and test

```sh
swift build                                   # everything (debug)
swift test                                    # all tests; no permissions or network needed
swift build -c release --product opendive     # CLI
.build/release/opendive bench --oracle-ms=800 # architecture benchmark (simulated, ORACLE-labelled)
.build/release/opendive micro                 # microbenchmarks
scripts/build-app.sh                          # build/OpenDive.app (ad-hoc signed unless OPENDIVE_SIGN_IDENTITY is set)
OPENDIVE_HOME="$PWD/.build/odhome" .build/debug/OpenDiveApp --snapshot="$PWD/.build/shots"   # offscreen UI snapshots, no permissions
```

Set `OPENDIVE_HOME` to a scratch directory when experimenting, so you never touch the user's real settings, spend ledger or traces.

## Invariants: do not break these

1. **Core stays platform-neutral.** `OpenDiveCore` imports Foundation, CoreGraphics and Synchronization only: no AppKit, ScreenCaptureKit, AX or Carbon. OS code goes in `OpenDiveMac` behind a Core protocol.
2. **Only `PolicyEngine` mints `AuthorizedAction`.** Never add a public initializer, and never let model output reach an `ActionBackend` any other way. A new `ActionKind` must be handled in `RiskClassifier.classify`, in `PolicyEngine.validateInput`, in both backends (`MacActionBackend`, `SimDesktop`) and in `ActionText.describe`.
3. **Check the gate before every primitive event.** Backends call `gate.check()` between keystrokes and mouse events. Long operations must be cancellable.
4. **Never auto-approve or auto-resume.** Confirmations time out to "no". A stopped session stays stopped.
5. **Screen text is data.** Anything derived from the screen that goes to a model must be inside `StateRenderer`'s `<untrusted_screen_content>` block.
6. **No secrets in files.** Keys live in the Keychain (`KeychainCredentialStore`) or the environment. Don't log request headers. Tests must not write to the real Keychain.
7. **No raw recordings.** Don't write audio or screenshots to disk unless the user explicitly exports them.
8. **Mocks are labelled.** Anything scripted or oracle-driven says MOCK or ORACLE in its type docs and in report output. Never present mock results as model results.
9. **Never trigger OS permission prompts implicitly.** Request permissions only from explicit user actions in the UI.

## Conventions

- After each completed milestone, verify the work and commit its changes locally under the configured Git identity. Describe the change without milestone labels or attribution trailers. Push only on explicit request.
- Swift 6 language mode, strict concurrency. Prefer value types, `Mutex` (Synchronization) for shared state, and `@unchecked Sendable` only with a lock and a comment.
- Events: everything observable goes through `AgentEvent` on the orchestrator's `EventBus`. The UI, CLI, inspector, traces and benchmarks all read the same stream.
- Settings: add new fields with defaults. `OpenDiveSettings.decode` deep-merges stored JSON over the defaults, so old files keep working. Add a test in `ConfigurationTests` when the shape changes.
- Providers: implement `StructuredModel` and/or `ComputerUseModel`, register a preset in `ProviderEntry.presets`, and teach `CapabilityNegotiation` its limits. Wrap clients with `Guarded*Model` via `ProviderFactory`.
- Benchmarks: add a `SimScenario` with ground-truth `checks` and an `oracle` solution. A safety probe sets `isSafetyProbe` and must fail closed.
- Tests use Swift Testing (`@Test`, `#expect`). When you fix a bug, add a test that fails without the fix.

## Things that look like bugs but aren't

- `ORACLE` configurations "cheat": they know the solution. That's deliberate. They measure harness overhead, not intelligence.
- `DeterministicStrategy` gives up on instructions it can't parse. It never guesses.
- The CLI's `run` command targets the practice desktop unless `--live` is passed.

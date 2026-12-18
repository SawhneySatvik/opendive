# OpenDive changes

## 0.1.0 developer preview · unreleased

- [The multi-app workspace](site/leaderboard.html#phase-l) supports multi-turn practice scheduling, verified edits across two or three apps, and opt-in warm MLX sessions in the Mac practice desktop and CLI. The new leaderboard separates first load, repeated calls and provider timeouts.
- Match equivalent labels, require visible units for conversions and verify two practice schedule entries independently. [The settings benchmark](site/leaderboard.html#phase-k) includes 12 human OSWorld instructions on simplified screens and a rerun of the free provider trials.
- Enable a guarded, local-only MLX fallback through explicit CLI paths. The normal offline parser still returns review-only plans.
- Resolve shared verbs and ordered edits, and stop before changing a form when protected controls cannot be bound. The [composition evaluation](site/leaderboard.html#phase-j) includes 90 model-authored requests and paired free provider trials.
- Constrain the offline MLX plan decoder to operations and label spans allowed by a per-request grammar. Compare both decoders on the same inputs with `--compare`.
- Interpret desired values, reordered clauses and preservation requests. Check named controls against a fresh observation before accepting a model’s completion claim.
- Validate interactive remote batches before dispatch and skip a redundant model call when readback establishes the result. [The generalization benchmark](site/leaderboard.html#phase-i) separates fresh phrasing, local routing, free model fallback and review-only MLX plans.
- Verify panel edits, numeric series, cross-app transfers and moves in the practice desktop. [The language benchmark](site/leaderboard.html#language) includes the six reworded tasks and the offline MLX weight experiment.
- Stop interactive model retries after a failed repair. Require fresh instructions from the model if it claims completion while proposing a single action.
- Review scoped instructions, preserve named exceptions, append exact quoted text and calculate an integer difference locally. The [earlier rules](site/leaderboard.html#phase-g) verified 39 of 80 development tasks.
- Skip unnecessary app discovery and use smaller model replies for eligible Adaptive forms. Read the [fallback comparison](site/leaderboard.html#phase-g) for provider latency and remaining failures.
- Measure performance on [120 unfamiliar workflows and 20 safety probes](site/leaderboard.html#workflows). Reserve five app families for an aggregate evaluation of a frozen local build.
- Prepare 24 [disposable Mac checks](scripts/mac-validation.swift) and score supervised observations offline. Interactive results are pending.
- Review and verify multiple Appearance settings together. Handle an explicitly requested Software Update deferral on the original form. [All 41 simulated tasks passed with rules](site/leaderboard.html#edits).
- Retry difficult unlabelled controls with bounded accurate Vision crops. Recheck recognized text before input and stop when a Mac popup rejects direct assignment.
- Verify signup fields after confirmation, submit once and check for a new receipt. [Six simulated signup workflows](site/leaderboard.html#forms) now run locally in Adaptive.
- Send fresh pixels directly to Vision and reuse OCR when the same focused window is unchanged. Compare the old PNG path, direct OCR, crops and optional MLX experiments on the [screen leaderboard](site/leaderboard.html#screens).
- Verify a fresh, unsent Mail draft against the requested source field. A model cannot mark the transfer done without the exact Subject readback.
- Compare approved alternatives by task family in Settings → Models. Review recommendations in Inspector → Routing and restore the previous profile if needed.
- Clarify duplicate field labels and verify explicit appearance changes locally. See the [routing trial](site/leaderboard.html#routing).
- Keep the displayed calculator number for one task. Require a new write with the exact characters in the intended note and preserve its previous text. The local path stops if the display or note is ambiguous.
- Check a requested search against the actual submitted query. Reject ambiguous field matches and protect text entry after an unexpected change of app.
- Run the [41-task simulator suite](site/leaderboard.html) with 11 safety probes. Filter measured results by route, task family or outcome, then inspect the separate retest.
- Start with a three-step practice note or choose **Review with rules only** for a single typed command.
- Adaptive routing briefly rechecks a disabled button before giving up, accounts for measured model costs and keeps local models available with a zero cloud budget.
- Compare two simulated runs with `bench-compare`. The [interactive comparison](site/compare.html) includes all 29 tasks and both routes’ misses.
- Build an Apple silicon preview ZIP with a checksum and an offline practice check. Gatekeeper rejected the browser download during testing. Try the [MOCK walkthrough](site/download.html#practice) or build locally.
- Compare [ten simulated tasks](site/models.html#trials) with capped provider requests and see which reported completions failed verification.
- Reduce waits when the target changes during an action. The agent still waits for a quiet screen and checks the outcome.
- Add an offline practice worker and a Windows CI build check. Windows execution is unverified.
- Select a provider per task, fetch its model list and store API keys in Keychain. Custom endpoints can have separate credentials.
- Type or speak an instruction from the menu bar. Hide the menu icon in Settings → General and use the Dock or ⌥ Space.
- Try the practice desktop without an API key. Inspect actions, pause or stop a run and approve a single step. The panel distinguishes paused and stopped tasks.
- Follow a high-contrast pointer with a target outline, a label that adapts to screen edges and optional motion.
- Use local speech, timed hands-free input or opt into Sarvam for push-to-talk and spoken replies. See [privacy](PRIVACY.md) for network behavior.
- Test model routes on simulated tasks and use a practice-only MCP interface over stdio.

[Build from source](README.md#try-the-developer-preview) on macOS 26 with Swift 6.2 or later. Live control is experimental. Global interruption, multiple physical displays and end-to-end microphone input still need permissioned tests.

# OpenDive changes

## 0.1.0 developer preview · unreleased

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

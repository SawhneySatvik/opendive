# OpenDive changes

## 0.1.0 developer preview · unreleased

- Use the macOS preview today. Windows and Linux are planned.
- Select a provider per task, fetch its model list and store API keys in Keychain. Custom endpoints can have separate credentials.
- Type or speak an instruction from the menu bar. Hide the menu icon in Settings → General and use the Dock or ⌥ Space.
- Try the practice desktop without an API key. Inspect actions, pause or stop a run and approve a single step. The panel distinguishes paused and stopped tasks.
- Follow a high-contrast pointer with a target outline, a label that adapts to screen edges and optional motion.
- Use local speech, timed hands-free input or opt into Sarvam for push-to-talk and spoken replies. See [privacy](PRIVACY.md) for network behavior.
- Test model routes on simulated tasks and use a practice-only MCP interface over stdio.

[Build from source](README.md#try-the-developer-preview) on macOS 26 with Swift 6.2 or later. Live control is experimental. Global interruption, multiple physical displays and end-to-end microphone input still need permissioned tests.

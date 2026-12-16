# OpenDive

**Give your desktop a task by voice or text. Follow each action and decide when to let it proceed.**

OpenDive is open source. Bring your own API key, run a local model or start with rules. The developer preview runs on macOS 26. Windows and Linux are planned.

[Install from source](#try-the-developer-preview) · [Watch the launch film](https://opendive.satviksawhney.in/#film) · [Voice demo](site/assets/films/voice-demo.mp4) · [What leaves your device](PRIVACY.md)

OpenDive starts on a simulated desktop. Try opening a form or drafting a message without an API key or permission to control real apps. A native Swift process reads the interface, chooses a step, checks the target and applies a safety policy before each action. Live control is experimental.

[![Voice workflow preview showing the command, draft and reply](site/assets/films/voice-short.gif)](site/assets/films/voice-short.mp4)

*Captioned workflow preview.* Hear the [spoken request and response](site/assets/films/voice-demo.mp4) or read the [transcript](site/assets/films/voice-demo.vtt). The [native practice run](site/assets/films/practice-run.mp4) separately shows the SwiftUI app rendered offscreen. Its harness supplies both approvals on a simulated desktop. No email was sent.

## Try the developer preview

On **macOS 26 or later** with Xcode 26 and Swift 6.2 or later, run the following commands. The [developer preview](CHANGELOG.md) is source-only. Local builds are ad hoc signed by default and have no notarization.

```sh
git clone https://github.com/SawhneySatvik/opendive.git
cd opendive
swift build
swift test
scripts/build-app.sh
open build/OpenDive.app
```

1. Open **Settings → General → Show OpenDive in the menu bar**. It starts on. Turn it off to use the Dock. **⌥ Space** opens the command bar in either setting.
2. Keep **Practice** selected and try “Open Signup, set Name to Ada”. Click the Lens to follow the task and inspect the result.
3. Use **Assist** to point without acting. **Copilot** lets you watch and intervene. **Autonomous** handles routine work within the policy. **Research** adds inspection tools. Preview fully parsed rule commands before acting if you want to review a plan.
4. During confirmation, **Esc** denies and **⌘ Return** allows one action. An unanswered confirmation expires as a denial.
5. Press **Esc twice**, **⌃⌥⌘.** or Stop. A stopped task needs a new instruction. In live mode, physical input can pause execution. Adjust pointer tolerance in Settings.

The source build uses ad hoc signing unless you supply `OPENDIVE_SIGN_IDENTITY`. Rebuilding may reset permission grants. Only grant the access needed for your test. Start live testing in a separate account with sample files. Verify global stop, overlays and input behavior on your setup before relying on them.

## Voice

Hold **⌥ ⇧ Space** to talk. The default uses on-device recognition. A timed hands-free session uses local recognition even when Sarvam is selected. Microphone access and any required language assets must be available.

For cloud speech, configure the Sarvam key in **Settings → Models**, disable Local-only and select **Sarvam AI** in **Settings → Voice**. Choose an input language or automatic detection, a reply language and a voice. Push-to-talk sends up to 29 seconds of audio and recognition hints to Saaras v4. Optional spoken replies send up to 280 characters to Bulbul v3. The app processes audio in memory. A real synthesized line was transcribed successfully. Live microphone behavior still needs testing.

## Models and data

Open **Settings → Models** or choose **Models → Models and API keys** in the menu bar. Choose Actions, Planning, Screen reading or Computer use. Pick a provider and enable it if needed. Save its key in Keychain, select **Fetch models**, then choose a compatible model and **Assign**. Use **Enter ID** for an unlisted model on supported routes. A separate **Test** request may incur charges. Clear an assignment to leave that role unused.

![Choosing a provider and model for one task](site/assets/app/models-light.png)

| Route | What it receives |
|---|---|
| Rules only | Task parsing and matching run locally. Voice is a separate setting. |
| Apple on-device | Local text with Apple Intelligence enabled |
| Ollama, LM Studio, llama.cpp, vLLM | Text and, for a visual role, images at your configured server |
| Anthropic, OpenAI | Task and screen text. Computer use can include screenshots and tool results. |
| Gemini, NVIDIA NIM, Sarvam, OpenRouter, custom compatible endpoints | Structured role requests, including task and interface text. A gateway may forward them. |

Local-only blocks remote model and Sarvam speech requests. It is off by default. A trusted private server requires explicit trust for its exact address with Local-only off. Your server and the apps you operate can make their own network requests. A configured key can enable a cloud role even in practice. Disabling remote screenshots still permits text such as transcripts, labels and OCR. Keep sensitive data out of tasks and visible windows.

Keys live in Keychain or environment variables. `OPENDIVE_HOME` redirects settings, traces and the spend ledger. It does not isolate Keychain. Optional history saves up to 12 instructions in Keychain. Traces are off by default. Review [privacy details](PRIVACY.md) before enabling full traces. Defaults are $0.50 per task, $5 daily and $50 monthly. Costs can be estimates. The last request can cross a limit, so set provider-side caps too.

## How it works

The agent observes, decides, acts and checks the outcome. Rules handle recognized commands. The adaptive router can ask a text, planning or visual model for steps. Only the policy engine can authorize an action. It checks risk, the app allowlist and current target before execution. Confirmation requests expire as a denial. Screen content is treated as untrusted input. These checks have limits. Inspect prompts and stop if the target changes.

- [Core](Sources/OpenDiveCore) contains the orchestrator, policy, simulator, providers and benchmarks.
- [Mac](Sources/OpenDiveMac) handles Accessibility, ScreenCaptureKit, input, speech and storage. [App](Sources/OpenDiveApp) owns the menu bar, command bar, overlay and settings.
- [CLI](Sources/opendive) uses the practice desktop by default. The [harness](Sources/OpenDiveHarness) is a synthetic native target for permissioned testing.

## Reproduce the measurements

On 16 December 2026, rules solved 24 of 29 simulated tasks and passed all seven safety probes. Gemini 3.5 Flash-Lite solved 25 of 29 in both semantic and adaptive modes. The adaptive median was 512 ms across the 25 successes. One run per task on an Apple M2 with 8 GB. These results measure the simulator. [Cloud summaries](site/data/cloud-benchmarks.json) · [Local model trials](site/local-models.html)

```sh
export OPENDIVE_HOME="$PWD/.build/dev-home"
swift build -c release --product opendive
.build/release/opendive run --arch=deterministic "Open Signup, set Name to Ada"
.build/release/opendive bench --oracle-ms=800
.build/release/opendive micro
.build/release/opendive bench-model --model=ollama/qwen3:0.6b
.build/release/opendive export-dataset --split=train --count=800 --out=.build/train.jsonl
.build/release/opendive export-dataset --split=evaluation --count=120 --out=.build/evaluation.jsonl
```

The model benchmark requires that model on your local server. ORACLE runs use known solutions to measure overhead. The exporter uses synthetic examples and separate evaluation scenarios. A rank-eight Qwen3 adapter regressed in our trial and is excluded from the app.

For MCP, start the CLI with `mcp --enable`. The stdio tools `run_task`, `observe` and `stop` use a fresh practice desktop and deny requests for confirmation. No live input or network listener is exposed.

## Deploy the website

Import this repository in Vercel and leave the root directory at the repository root. [vercel.json](vercel.json) rebuilds the ten pages, checks local links and assets, and publishes the static files in `dist/`. The website needs no model keys or other environment variables.

## Contribute

Run `swift build`, `swift test`, `python3 scripts/test-mcp.py` and `python3 scripts/check-site.py`. Edit fragments in `site/src/` and regenerate with `python3 scripts/build-site.py`. Open `site/index.html` locally. Use `scripts/export-demo.sh` with FFmpeg to regenerate the native demo. Use invented examples in bug reports. For sensitive issues, contact the [maintainer](https://github.com/SawhneySatvik) privately before posting details.

[Architecture](ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT license](LICENSE) · [Font licenses](site/assets/fonts/LICENSES.txt)

OpenDive is an independent project and is not affiliated with OpenAI or Apple.

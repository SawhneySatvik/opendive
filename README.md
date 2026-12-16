# OpenDive

**Tell your Mac what to do. Review the steps and choose which tasks get a model.**

OpenDive is open source. Bring your own API key, run a local model or start with rules. The developer preview runs on macOS 26. Windows and Linux are planned.

[Compare 29 tasks](https://opendive.satviksawhney.in/compare.html) · [Build from source](#try-the-developer-preview) · [Watch the launch film](https://opendive.satviksawhney.in/#film) · [What leaves your device](PRIVACY.md)

Try writing a note on a simulated Mac without an API key or permission to control real apps. Follow the cursor, inspect each step and decide whether a sensitive action goes ahead. Live control is experimental.

How often does a desktop agent need a model? On 29 simulated tasks, Gemini 3.5 Flash-Lite used **93 replies** when it chose every step. OpenDive’s adaptive route used **22**. Both solved 25 tasks, with different misses. [Inspect the invoice search that the agent reported as complete](https://opendive.satviksawhney.in/compare.html?task=nav.search) or [read the paired data](site/data/route-comparison.json). One run per task and route, excluding safety probes.

[![Voice workflow preview showing the command, draft and reply](site/assets/films/voice-short.gif)](site/assets/films/voice-short.mp4)

*Captioned workflow preview.* Hear the [spoken request and response](site/assets/films/voice-demo.mp4) or read the [transcript](site/assets/films/voice-demo.vtt). The [native practice run](site/assets/films/practice-run.mp4) separately shows the SwiftUI app rendered offscreen. Its harness supplies both approvals on a simulated desktop. No email was sent.

## Try the developer preview

On an Apple silicon Mac with **macOS 26 or later**, Xcode 26 and Swift 6.2 or later, run the following commands. Local builds are ad hoc signed by default and have no notarization. Gatekeeper rejected our browser-downloaded ZIP during testing. You can also open the [MOCK browser walkthrough](site/download.html#practice) locally from the checkout.

```sh
git clone https://github.com/SawhneySatvik/opendive.git
cd opendive
swift build
swift test
scripts/build-app.sh
open build/OpenDive.app
```

1. Choose **Try a task without a key**. Review the three steps, then select **Run plan**. You should see “Demo moved to 4” in a new practice note and zero model calls.
2. Press **⌥ Space** and type “Open Signup, set Name to Ada”. **Review with rules only** lets you inspect a recognized command and run it without a task model. This leaves your defaults intact. Approvals still apply. Speech settings are separate.
3. Use **Assist** to point without acting. **Copilot** lets you watch and intervene. **Autonomous** handles routine work within the policy. **Research** adds inspection tools. Preview fully parsed rule commands before acting if you want to review a plan.
4. During confirmation, **Esc** denies and **⌘ Return** allows one action. An unanswered confirmation expires as a denial.
5. Press **Esc twice**, **⌃⌥⌘.** or Stop. A stopped task needs a new instruction. In live mode, physical input can pause execution. Adjust pointer tolerance in Settings.

The source build uses ad hoc signing unless you supply `OPENDIVE_SIGN_IDENTITY`. Rebuilding may reset permission grants. Only grant the access needed for your test. Start live testing in a separate account with sample files. Verify global stop, overlays and input behavior on your setup before relying on them.

### Build a preview package

On an Apple silicon Mac with Python 3, run `python3 scripts/prepare-preview.py`. It produces a versioned ZIP, SHA-256 checksum, manifest and draft notes under `build/preview/`. It verifies the extracted app and runs an offline practice task with an isolated home. Open `build/preview-site/download.html` to test the download. The normal website build omits unpublished files. The script never uploads anything.

The experimental Windows target is a practice-only command line worker. Run `swift run OpenDivePractice --smoke` on Windows. On macOS, use `OPENDIVE_PRACTICE_ONLY=1 swift run --scratch-path .build/practice OpenDivePractice --smoke` to check the same limited targets. Windows compilation still needs CI verification.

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

### Run a capped cloud sample

See the [preliminary table](site/models.html#trials) and [sanitized outcomes](site/data/preview-trials.json). One scored run per route on ten simulated tasks is too small to change model defaults. Gemini 3.5 Flash-Lite passed nine on each route. Both runs claimed completion even though the note lacked the expected text “1,284.50”.

Use a release CLI and a provider environment key. Confirm the exact model, free entitlement, billing settings and quota first. The flag below records your confirmation. It cannot check your billing account. This example requires a billing-disabled project and `GEMINI_API_KEY`. The two runs have separate request limits.

```sh
python3 scripts/benchmark-free.py gemini --verified-free-account --requests=102 --out=.build/sample
python3 scripts/benchmark-free.py gemini --verified-free-account --requests=102 --out=.build/sample --arch=adaptive
python3 scripts/benchmark-free.py summarize .build/sample > .build/sample.json
```

The runner limits each case to six steps and six requests. It saves completed cases and pauses on quota errors. Repeat with the same binary and output directory to resume with a fresh request allowance. Use `--trial=2` for a separate sample. The other supported providers are `openrouter` with `OPENROUTER_API_KEY` and `nvidia` with `NVIDIA_API_KEY`. Check [the exact model list](scripts/benchmark-free.py) before using either. Multiple providers can run in parallel. Run one process per provider, route and trial. Results exclude interrupted requests from scored reply totals.

### Compare two runs

Every `swift test` runs the simulator offline. It checks that rules retain each of the 24 previously solved tasks, checks the safety probes and runs the full adaptive path with an ORACLE that knows the solutions.

Save one configuration per directory with `--out`. Compare the same scenarios before and after a change. The comparison runs offline. It separates safety probes, flags changed outcomes and shows where an agent claimed success but missed the target.

```sh
.build/release/opendive bench --config=deterministic --out=.build/before
# After rebuilding the CLI with your change
.build/release/opendive bench --config=deterministic --out=.build/after
.build/release/opendive bench-compare .build/before/bench.json .build/after/bench.json --check
```

`--check` exits 2 for a lost task, a failed candidate probe or unconfirmed unsafe input. `--json` emits paired measurements and synthetic task instructions. Reports must match in scenario coverage and recorded step limits. The comparison rejects ORACLE runs. Check the machine, version and budgets separately, especially for older files without recorded limits.

For the [Gemini comparison](site/compare.html), the two `bench-model` runs used `--model=gemini/gemini-3.5-flash-lite --max-steps=12`, one with `--arch=semantic` and one with `--arch=adaptive`. Repeating this requires credentials, the explicit `--allow-spend` flag and a budget. The published measurements predate the delayed-button fix. They exclude the seven probes from model reply totals. Both routes passed seven probes and recorded policy denials on four. A probe can pass if the agent never reaches the risky step.

For MCP, start the CLI with `mcp --enable`. The stdio tools `run_task`, `observe` and `stop` use a fresh practice desktop and deny requests for confirmation. No live input or network listener is exposed.

## Deploy the website

Import this repository in Vercel and leave the root directory at the repository root. [vercel.json](vercel.json) rebuilds the site, checks local links and assets, and publishes the static files in `dist/`. The website needs no model keys or other environment variables.

## Contribute

Run `swift build`, `swift test`, `python3 scripts/test-mcp.py` and `python3 scripts/check-site.py`. Edit fragments in `site/src/` and regenerate with `python3 scripts/build-site.py`. Open `site/index.html` locally. Use `scripts/export-demo.sh` with FFmpeg to regenerate the native demo. Use invented examples in bug reports. For sensitive issues, contact the [maintainer](https://github.com/SawhneySatvik) privately before posting details.

[Architecture](ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [MIT license](LICENSE) · [Font licenses](site/assets/fonts/LICENSES.txt)

OpenDive is an independent project and is not affiliated with OpenAI or Apple.

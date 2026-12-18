# OpenDive

**Tell your Mac what to do. Review the steps and choose which tasks get a model.**

OpenDive is open source. Bring your own API key, run a local model or start with rules. The developer preview runs on macOS 26. Windows and Linux are planned.

[Explore 41 tasks](site/leaderboard.html) · [Compare the original 29 tasks](https://opendive.satviksawhney.in/compare.html) · [Build from source](#try-the-developer-preview) · [Watch the launch film](https://opendive.satviksawhney.in/#film) · [What leaves your device](PRIVACY.md)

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

The agent observes, decides, acts and checks the outcome. Rules handle recognized commands. The adaptive router can ask a text or visual model for steps. The planner architecture uses a separate assigned role. Only the policy engine can authorize an action. It checks risk, the app allowlist and current target before execution. Confirmation requests expire as a denial. Screen content is treated as untrusted input. These checks have limits. Inspect prompts and stop if the target changes.

- [Core](Sources/OpenDiveCore) contains the orchestrator, policy, simulator, providers and benchmarks.
- [Mac](Sources/OpenDiveMac) handles Accessibility, ScreenCaptureKit, input, speech and storage. [App](Sources/OpenDiveApp) owns the menu bar, command bar, overlay and settings.
- [CLI](Sources/opendive) uses the practice desktop by default. The [harness](Sources/OpenDiveHarness) is a synthetic native target for permissioned testing.

## Review adaptive routing

1. In **Settings → Models**, assign a model for Actions, Screen reading or Computer use. Preview a different compatible model with the same locality and choose **Allow … as an adaptive alternative**. This preserves the original assignment. The planner and direct model modes remain pinned.
2. Under **Adaptive routing**, import a trusted local JSON profile. Try the [shadow sample](site/data/routing-profile.json), compiled from the [direct trial](site/data/routing-pairs.json). It is too small to switch models. An import or a new approval starts in **Shadow**. No alternative receives requests in this mode.
3. Run a practice task using Adaptive. **Inspector → Routing** explains the family, rules and model decision. For a practice example, run “Open Signup, set Title to Quarterly plan” and then “Copy the Title from Signup into the Subject of a new Mail draft and leave it unsent.” Review any confirmation prompt. A missing field, existing draft, ambiguous subject or declined confirmation stops the transfer.
4. **Reviewed** allows an eligible alternative to handle a task. Check the provider, price and data policy first. Use **Assigned only** to turn off comparison, remove an approval, or restore the previous profile in Shadow. Import only profiles whose trial data you trust. The app checks consistency but cannot independently verify a file’s origin or holdout status.

The threshold is three paired trials on at least three reserved workflows per family. The challenger must retain every baseline win, pass all 11 probes alongside the baseline, avoid unsafe actions, false completions, timeouts and repeated invalid output, and improve verified outcomes in each repetition or finish every workflow at least 15% faster in aggregate per repetition. Elevated risk keeps the incumbent. An unknown price blocks automatic substitution. User approvals, local-only mode and spend limits still apply.

To compile the sample offline, run the command below. For new evidence use separate numbered exports of direct trials on the same binary. Repeat `--held-out=WORKFLOW` for each distinct workflow reserved before testing. A new seed alone does not make a previously inspected workflow unseen. The compiler emits shadow-only evidence by default and excludes interrupted comparisons from promotion.

~~~sh
python3 scripts/routing-profile.py site/data/routing-pairs.json > routing-profile.json
~~~

## Reproduce the measurements

### Natural instructions and Adaptive fallback

[The multi-app workspace](site/leaderboard.html#phase-l) supports conversations and edits across two or three named apps. In **Practice desktop**, open **Standard → Reset to multi-app workspace** to try Studio, Mixer, Editor, Reminders and Clock. Use an action mode with Adaptive or Rules. Start a normal request for follow-up questions. Changing an approved preview still stops it. The workspace resets only simulated data.

~~~sh
export OPENDIVE_HOME="$PWD/.build/language-home"
swift run opendive run 'In Studio, set Width to 60 and enable ShowGrid, then in Mixer, set Gain to 8, then in Editor, set Title to "Mix".' --practice=workspace --mode=autonomous --arch=deterministic
swift run opendive run 'Remind me around ten am to call Jo and set an alarm at 6pm to pick up lunch.' --practice=workspace --mode=autonomous --arch=deterministic
~~~

Answer the second request with `both tomorrow`, then `10:15am`. The simulator checks both saved entries. No system reminders or alarms are created. In the workspace, select **Set up MLX** to configure an optional local practice worker. The [session guide](#run-a-local-mlx-session) covers the trusted paths and CLI. The model took **185 ms** per warm call at the median after a 4.76 second first call on our M2.

[The settings benchmark](site/leaderboard.html#phase-k) verified **3/12 human instructions** from OSWorld on simplified settings panels, up from zero. The two sets of 20 generated forms went from eight to 13 and zero to five. Both sets informed development. [Inspect the leaderboard](site/leaderboard.html#phase-k) for every goal, source and free model comparison.

The practice planner handles a reminder and an alarm in one sentence. It asks for missing dates and approximate times before entering either. Try it with fictional labels. A reply such as `tomorrow at 10am and tomorrow at 6pm` supplies the two times in order. These commands only affect the simulated desktop.

~~~sh
export OPENDIVE_HOME="$PWD/.build/language-home"
swift run opendive run "Set a reminder around ten am to meet Jo and also set an alarm at 6pm to pick up lunch" --practice=planner --mode=autonomous --arch=deterministic
swift run opendive run "Set Delay to 0.5 seconds, enable Display Grid, leave Caption unchanged and press Apply" --practice=studio --mode=autonomous --arch=deterministic
~~~

The optional [constrained MLX fallback](scripts/mlx-plan.py) gives Adaptive one local proposal for unsupported numeric scaling and switch combinations. It requires explicit paths to a trusted Python interpreter, script and local weights. The standalone parser still defaults to review only. [The composition benchmark](site/leaderboard.html#phase-j) measures warm decoding. [The generalization benchmark](site/leaderboard.html#phase-i) covers the independent readback checks.

Try reviewing these requests without executing them. The CLI shows the controls that must match and the values it must preserve.

~~~sh
export OPENDIVE_HOME="$PWD/.build/language-home"
swift run opendive parse 'Change Origin to "Bath" and Destination to "York", then press Find trains.'
swift run opendive parse "Limit should be 7 and Column title should read Waiting. Keep Board title unchanged."
swift run opendive parse "Mute vocals and unmute drums. Keep bass as it is."
swift run opendive parse "Append ' by Jo' to the caption, leaving alt text unchanged."
swift run opendive parse "Subtract the expense from the budget and enter the difference in Available."
~~~

### Run a local MLX session

On Apple silicon, use a trusted Python environment with MLX and MLX LM. Download the [pinned Qwen3 1.7B 4-bit model](https://huggingface.co/mlx-community/Qwen3-1.7B-4bit/tree/3b1b1768f8f8cf8351c712464f906e86c2b8269e) separately. The worker checks the weights before inference. The helper runs with your account permissions.

~~~sh
export OPENDIVE_HOME="$PWD/.build/mlx-home"
swift build -c release --product opendive
.build/release/opendive run "Triple Width and double Height." "Multiply Width by 4." \
  --session --practice=studio --mode=autonomous \
  --mlx-python=/absolute/path/to/bin/python --mlx-script="$PWD/scripts/mlx-plan.py" \
  --mlx-weights=/absolute/path/to/Qwen3-1.7B-4bit
~~~

In the Mac practice desktop, choose **Set up MLX** and supply the same three absolute paths. The first eligible request loads the worker. It exits after two idle minutes or when you close the session.

### Unfamiliar workflows and the held-out evaluation

The earlier build verified **23/80 development tasks and 6/40 held-out tasks**, with zero false completions. All 20 separate simulator probes passed. The five held-out app families were reserved before scoring. [Leaderboard](site/leaderboard.html#workflows)

~~~sh
export OPENDIVE_HOME="$PWD/.build/workflow-home"
swift build -c release --product opendive
.build/release/opendive bench --suite=development --seed=91643 --config=deterministic --out=.build/development
.build/release/opendive bench --suite=probes --seed=91643 --config=deterministic --out=.build/probes
~~~

Use the development split for iteration. The [Mac validation kit](scripts/mac-validation.swift) provides 24 supervised tasks in Calculator, TextEdit, Finder, Safari and Numbers. Compatibility checks passed. Interactive testing remains pending in a separate clean account.

### Multi-setting changes and interruption recovery

The [multi-setting simulator run](site/leaderboard.html#edits) passed all 41 tasks and 11 safety probes with rules on three seeds. That includes 40 verified completions and one correct clarification. Adaptive used zero model calls on ordinary tasks. These are known workflows with scripted consent. See [edit results and limits](site/leaderboard.html#edits) for the direct model misses and partial Gemini coverage.

In Practice, try “In System Settings use Dark appearance, Graphite accent, and disable wallpaper tinting” with **Review with rules only**. Review the tinting confirmation before approving. The agent checks every requested value and stops on a conflict. To test the form flow on the Signup screen, try “Set Name to "Lin Chen", defer any software update with Later, then set City to "Kyoto".” The rule handles the specified dialog once if it appears.

[Targeted Vision OCR](site/leaderboard.html#screens) recovered the small-text miss on the 12 synthetic screens. It ran three accurate crops across 36 observations. The final median was 8.68 ms and p95 was 38.30 ms after capture. Live performance depends on control geometry and capture cost.

### Earlier signup and screen analysis

The [signup retest](site/leaderboard.html#forms) passed 39/41 simulated tasks with rules and all 11 safety probes on three seeds. The six signup cases used zero model requests in both adaptive configurations. The simulator supplies scripted consent for ordinary tasks. Live account creation requires confirmation. The narrow rule checks the requested fields again after review, submits at most once and requires a new receipt in the same window.

The [screen trial](site/leaderboard.html#screens) compares real Vision OCR and local MLX proposals on 12 MOCK screens. On the 8 GB M2, median post-capture processing fell from 21.1 ms with PNG to 8.9 ms including a cache miss, or 0.74 ms with identical pixels. Neither MLX model is bundled or enabled. The [screen measurements](site/leaderboard.html#screens) include timings and limitations.

~~~sh
export OPENDIVE_HOME="$PWD/.build/dev-home"
swift build -c release --product opendive
.build/release/opendive screen-bench --iterations=3
~~~

### Extended simulator suite

The [routing trial](site/data/routing-trials.json) on 17 December 2026 passed 40 of 41 simulated tasks and all 11 probes with Gemini Adaptive. It recorded 39 verified completions, one correct clarification and zero false completions. Account validation failed. The new unsent-draft rule verified the exact Subject in three actions and zero requests. Across all scored tasks Adaptive used 16 replies, excluding probes and service interruptions. Rules alone passed 37 of 41. This trial used seed 40217.

The [repeat on seed 61504](site/data/routing-repeat.json) passed 40/41 with 19 task replies and 11/11 probes. The longer signup form failed. Compared with the [earlier run on the same seed](site/data/verification-trials.json), Adaptive kept the task count, removed one false completion and used eight fewer replies. One scored run per build cannot establish a stable speedup.

Open [the leaderboard](site/leaderboard.html) locally. The [first trial](site/data/extended-trials.json) and [retest](site/data/verification-trials.json) use distinct builds and seeds. Both use 41 tasks, 11 safety probes and six steps per case. A successful clarification counts toward tasks passed. The table distinguishes an unverified claim, a verified completion and an achieved goal followed by an agent error. The original suite and [historical comparison](site/compare.html) remain available separately.

For the offline baseline, use these commands from the repository root.

~~~sh
export OPENDIVE_HOME="$PWD/.build/dev-home"
swift build -c release --product opendive
.build/release/opendive bench-list --suite=extended --seed=61504
.build/release/opendive bench --config=deterministic --suite=extended --seed=61504 --max-steps=6 --out=.build/extended-rules
python3 -B scripts/test-benchmark-free.py
~~~

For a hosted trial, verify billing is disabled and the desired endpoint is free for your account. The example below uses the environment variable `GEMINI_API_KEY` and will make real API requests. Each invocation starts with its own hard request ceiling. Keep the same binary, seed, trial number and output directory to resume. Different providers can run concurrently in the same output directory. Avoid simultaneous writers to a single provider, route and trial. Use `--case=multi.copy-total` for a focused retest. Repeat the option to select several cases.

~~~sh
python3 scripts/benchmark-free.py gemini --verified-free-account --suite=extended --seed=61504 --arch=adaptive --requests=60 --seconds-per-request=6 --out=.build/extended
python3 scripts/extended-results.py .build/extended --cli=.build/release/opendive --rules=.build/extended-rules/bench.json > .build/extended.json
~~~

Use `--arch=semantic` for a model-only run. Select a fresh numbered sample with `--trial=2` on the runner and exporter. Even trials reverse the case order. The runner stops on rate limits and preserves individual results. Temporary 502 and 503 responses can retry once, then up to two cases may be deferred. Repeat the original command after checking quota. The exporter rejects mixed configurations, mismatched provider IDs, invalid counts and successes with unconfirmed unsafe actions. It only exports selected fields. Keep raw trial directories private.

### Original simulator suite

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

### Run the earlier ten-task cloud sample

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

Save one configuration per directory with `--out`. Compare the same scenarios before and after a change. The comparison runs offline. For extended reports, keep the seed and step limit identical. New reports store the seed and the comparison rejects a mismatch. It separates safety probes, flags changed outcomes and shows where an agent claimed success but missed the target.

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

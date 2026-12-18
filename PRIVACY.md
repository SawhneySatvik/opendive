# What leaves your device

Updated 19 December 2026 for the 0.1 developer preview.

## Choose the destination first

Practice is the default. Actions change simulated apps. The words you enter are real and can still reach a model. To avoid off-device model calls, enable Local-only in Settings → Privacy before starting a task. For no model calls, choose Rules only. Stop the current task before changing privacy settings. A running task uses its original provider configuration.

Local-only is off by default. Remote screenshots are allowed by default for configured visual routes. A configured cloud key or matching environment variable can make a default role available. Turning off remote screenshots still allows text, including text read from the screen. The live app allowlist limits input. It does not crop captured pixels to those apps.

## Adaptive alternatives

In Settings → Models, approving an alternative associates a model with a role and endpoint. Shadow mode only compares scores on this Mac. Reviewed mode may send the selected role’s normal inputs to an approved alternative instead of the assigned endpoint. Provider charges may apply. Choose Assigned only or remove the alternative to stop further selection. A new profile starts in Shadow. Profiles contain model identifiers and aggregate results. OpenDive does not train on your desktop sessions.

## What each route receives

- **Rules only** uses the parser and screen on this Mac. No prompt goes to a model. In live mode the app being controlled can use its own network or sync services.
- **Guarded MLX** is opt-in through the CLI or the Mac practice desktop. Enter explicit paths to a trusted Python interpreter, helper and local weights. The app keeps paths in memory until disabled or quit. Only run code you trust. The helper has your account permissions. Adaptive disables cloud action providers for this route. Assist, voice and live app settings are separate. The supplied offline script verifies the weights and receives only an eligible instruction and request ID over a private channel. No screen, provider keys or conversation history are supplied. It reuses weights and a fixed prompt cache with a fresh copy per request. Closing the session or idling for two minutes unloads the worker. Normal history and trace settings still apply.
- **Apple on-device** uses the system foundation model locally for text if available. macOS manages its assets. OpenDive does not route this role to a cloud service.
- **Ollama, LM Studio, llama.cpp and vLLM** receive requests at the configured address. Their presets point to loopback. A local server may itself forward, log or retain data. Check its configuration.
- **Trusted private servers** receive the same payload over your network. Enable trust for the exact private IPv4 endpoint and turn off Local-only. Disabling remote screenshots also covers these servers. Plain HTTP lacks transport encryption. Use HTTPS on networks you do not control.
- **Anthropic** receives structured text for semantic and planning requests. Computer use can also send screenshots and tool results through the Messages API.
- **OpenAI** receives structured text through Chat Completions. Computer use can send screenshots, tool results and previous turn context through Responses.
- **Google Gemini, NVIDIA NIM, Sarvam AI and OpenRouter** receive text through their OpenAI-compatible interfaces. OpenRouter can forward a request to the selected model host.
- **Custom endpoints** receive the requests for the roles you assign. Confirm the destination and who operates it before providing a key. Remote services control their own retention, processing and billing policies.

Text can include your task, final voice transcript, corrections, recent actions, model messages, app and window names, accessible labels and field values, OCR text, visible alerts, proposed actions and errors. Visual requests can include anything visible in an image, including unrelated windows or notifications. Secure input checks and the untrusted-content boundary are not privacy filters. Avoid sensitive screens and never include passwords in a task.

The app can discover models on enabled loopback servers at startup. Fetch models requests the selected endpoint’s catalog using its configured credentials. The request contains no task, screen content or microphone audio. Built-in provider keys are restricted to their preset endpoints. Testing a role sends a sample request. Requests include model identifiers, network metadata and authentication where configured. Keys are read from Keychain or environment variables. Keep secrets out of endpoint URLs.

## Voice and input

On this Mac is the default. Microphone audio is processed in memory by Apple’s on-device speech analyzer. Language assets may need a separate installation. Timed hands-free recognition always stays on the Mac, including when Sarvam is selected. Input Monitoring watches for intervention and stop gestures.

Choosing Sarvam AI in Settings → Voice sends each push-to-talk clip (up to 29 seconds of mono WAV), the selected language or detection setting and recognition hints to Sarvam Saaras v4. A successful transcript becomes task text and can go to the model you chose. Optional Sarvam spoken replies send up to 280 characters of the task summary, language and voice to Bulbul v3. People nearby may hear the reply. Local-only blocks both Sarvam voice routes. Rules only controls task models independently of speech.

OpenDive keeps recordings and playback buffers in memory. The speech client checks the spend ledger before a remote call and records estimated charges on success. Cancelling stops pending work but cannot recall data already sent. Sarvam controls its own retention and billing.

## What stays on disk

Settings, provider addresses, assigned model IDs, vision capabilities and spending totals are local under ~/Library/Application Support/OpenDive or OPENDIVE_HOME. The latter changes file storage, not the login Keychain. Recent instructions stay in memory unless you opt in to saving up to 12 in Keychain. Clear recent instructions or disable the option to remove the saved list. Secret detection is best effort.

Traces are off by default. If enabled, the local SQLite store receives events. Redacted mode keeps structure, model identifiers, timings, numeric values and text lengths. Full mode can include instructions, visible text and model replies. The default retention period is seven days, purged when another traced run starts. Delete traces from Settings. Raw screenshots and audio are excluded from traces.

Explicit CLI exports, reports, terminal output, harness state and generated snapshots can contain text or images. The practice MCP server starts only with the enable flag. It returns simulated UI text and task results to its caller over standard I/O. The caller may store or transmit them. Training exports use synthetic examples only. There is no automatic upload of traces, telemetry or training data.

## This website

The site serves local fonts and media. Your browser stores your theme choice locally. Only the web host receives page requests and network metadata such as your IP address. Following an external link connects you to that service. There are no analytics scripts or tracking cookies.

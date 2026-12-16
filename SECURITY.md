# Reporting a vulnerability

Use **Security → Report a vulnerability** on the upstream GitHub repository for a private report. If that channel is unavailable, open an issue requesting a private contact without describing the flaw. Never post an exploit, API key, trace, recording or personal data in a public issue.

Include the affected commit, macOS version, mode, target, expected policy decision and minimal reproduction using invented examples. Explain whether live input, a provider, permissions or a confirmation were involved. The current development branch is the only supported version.

Treat unexpected input, continued execution after Stop, prompt injection, unintended provider traffic, or leaked credentials as security issues. Stop and quit OpenDive, revoke its permissions and rotate any exposed keys. Keep real data out of test runs.

## Boundaries and limitations

Treat screen text, model proposals and remote servers as untrusted. Only the policy engine can authorize input. A confirmation covers one step, and a plan review never waives later risk checks. A misleading label or a change between checking and typing can still cause unintended input.

Start with practice. For live testing, use a separate account with invented examples, limit the apps OpenDive can act on and verify the stop shortcut first. A trusted network server can read what it receives. Use servers you control and prefer encrypted connections. Traces and spoken replies may disclose sensitive content.

See [execution boundaries](ARCHITECTURE.md) and [data flow](PRIVACY.md). Live control remains experimental.

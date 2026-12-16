# Contributing to OpenDive

Read the [architecture](ARCHITECTURE.md), [agent guidelines](AGENTS.md) and [security policy](SECURITY.md). Use macOS 26 and Xcode 26 with Swift 6.2 or later.

```sh
export OPENDIVE_HOME="$PWD/.build/dev-home"
swift build
swift test
.build/debug/opendive run --arch=deterministic "Open Signup, set Name to Ada"
```

The default target is a simulated desktop. Reproduce bugs there and add a Swift Testing regression. Keep OS code in OpenDiveMac and let PolicyEngine authorize every backend action. Test cancellation, stale state and refusal for changes that can affect input. Never weaken an existing safeguard to increase the pass rate.

Keep pull requests focused. Describe behavior, commands run and any checks that still need a Mac with permissions. For UI changes, use the offscreen snapshot command in AGENTS.md with a fresh scratch home and sample files. For benchmarks, state the machine, sample sizes, suite, budget and whether each run used a real model, rules or an ORACLE. Never commit keys, user data, weights or raw traces.

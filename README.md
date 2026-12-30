# Skerry

A native macOS app that sits in the notch and shows what your local AI coding agent sessions are doing. Approve or deny a permission request without switching windows; click a session to bring its terminal to the front.

Status: milestone 1 (Claude Code only). See [docs/spec.md](docs/spec.md) for the design, the hard rules, and what is still unverified.

## What it promises

- Event-driven only. No polling of processes, git, or transcript folders.
- The hook never delays or breaks the agent: if Skerry is not running, the agent behaves as if Skerry were not installed.
- No hook is written into your `settings.json`. Hooks ship as a Claude Code plugin, installed only when you click Install.
- It never takes keyboard focus and never moves the pointer.
- "Remove everything" removes the plugin and every file Skerry created.

## Build and run

Requires macOS 14 or later and Swift 6. The Command Line Tools are enough; Xcode is not needed.

```sh
swift build
swift test
swift run Skerry
```

With the Command Line Tools and no Xcode, `swift test` can fail with `plugin for module 'TestingMacros' not found`. The plugin is installed but Swift Package Manager does not pass its folder. Pass it yourself:

```sh
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

To check the look without launching the app, draw the island with sample sessions into PNG files:

```sh
swift run Skerry --snapshot /tmp/skerry-snapshots
```

Run `swift build` before `swift run Skerry`: the app copies the `skerry-hook` binary that sits next to it into its plugin.

On first launch a window lists what installing does. Click **Install Claude Code plugin**, then restart running Claude Code sessions (or run `/reload-plugins` in them).

## Layout

| Path | Role |
|---|---|
| `Sources/SkerryCore` | Envelope types, Claude payload decoding, session state reducer, bridge socket, plugin generation. No AppKit. |
| `Sources/skerry-hook` | The executable Claude Code's hooks run. Forwards one event; waits for a decision only on permission requests. |
| `Sources/Skerry` | The app: notch panel, session list, approval card, Doctor window. |
| `Tests/SkerryCoreTests` | Swift Testing suite for the core. |

## Licence

MIT. See [LICENSE](LICENSE).

## Note for contributors

Views keep state as `State<T>` storage instead of the `@State` attribute. In the macOS 27 SDK `@State` is a macro, and its plugin ships only with Xcode; the explicit form builds with the Command Line Tools too.

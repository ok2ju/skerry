# Skerry

A native macOS app that sits in the notch and shows what your local AI coding agent sessions are doing. Approve or deny a permission request without switching windows; click a session to bring its terminal to the front.

Status: milestones 1 to 3 (Claude Code and Codex). Most of milestone 2 was built where no window can be shown, so it compiles and its logic is tested, but it has not been seen on a real screen. Codex support (milestone 3) was written from OpenAI's documentation and has not yet been run against a real Codex. See [docs/spec.md](docs/spec.md) for the design, the hard rules, and what is still unverified.

## What it promises

- Event-driven only. No polling of processes, git, or transcript folders.
- The hook never delays or breaks the agent: if Skerry is not running, the agent behaves as if Skerry were not installed.
- No hook is written into your agent configuration (`settings.json`, `hooks.json`, `config.toml`). Hooks ship as a plugin for each agent, installed by that agent's own command-line tool, and only when you click its Install button.
- It never takes keyboard focus and never moves the pointer.
- "Remove everything" removes the plugins and every file Skerry created.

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

On first launch a window lists what installing does. There is one Install button per agent.

- **Install Claude Code plugin**, then restart running Claude Code sessions (or run `/reload-plugins` in them).
- **Install Codex plugin**, then start a new Codex session, run `/hooks` in it, and trust the Skerry hooks. Codex does not run a plugin's hooks until you have done this, and Skerry cannot do it for you.

## Codex

Codex sessions share the island with Claude Code sessions: idle, running, needs approval, finished, the subagent count, and the jump to the terminal. What differs comes from Codex itself:

- While a request waits for your answer in the island, Codex does not show its own prompt; it shows "Waiting for your answer in Skerry". **Answer in terminal** brings Codex's prompt up. If the island cannot be seen (a full-screen app is in front) or you are already looking at that terminal tab, Skerry hands the request back at once and Codex asks in the terminal as usual.
- A card that nobody answers goes away after 10 minutes, when Codex stops waiting for the hook.
- Codex reports no failed turns, no "needs input", and no session title, so a Codex row is named after its folder and never shows those two states.
- After a Skerry update, Codex keeps running its own copy of the hook. To refresh it, use "Remove everything" and install again; Codex then asks you to review the hooks again.

## Settings

In the menu bar item, under "Settings and Doctor…":

| Setting | Default | What it does |
|---|---|---|
| Open when the pointer rests on the island | on | Hover opens the island. A click always works. |
| Show a short note when a session finishes | on | One line under the notch for 3 seconds. |
| Stay closed while you are looking at the session's terminal | on | No card and no note for the tab you already have in front. Works in Ghostty, iTerm2, and Terminal.app, with or without tmux. macOS asks once for permission to control the terminal. |
| Hide over full-screen apps | on | The island is not shown in a full-screen app's Space. |
| Remove finished sessions from the list after 30 minutes | on | The row goes; the session is untouched and returns at its next event. Failed rows stay until you remove them with "×". |
| Allow and deny from the keyboard | off | Control-Option-Command-Return allows and Control-Option-Command-Escape denies the card that shows these keys, and only while that card is open on screen. |

A click on a row brings its terminal to the front: the exact tab in Ghostty, iTerm2, and Terminal.app, the exact pane in tmux, and the app only for VS Code and its forks.

## Layout

| Path | Role |
|---|---|
| `Sources/SkerryCore` | Envelope types, the list of agents (`Agent.swift`), one payload decoder and plugin per agent (`Claude.swift`, `Codex.swift`), the shared session state reducer, bridge socket. No AppKit. |
| `Sources/skerry-hook` | The executable the agents' hooks run (`skerry-hook claude`, `skerry-hook codex`). Forwards one event; waits for a decision only on permission requests. |
| `Sources/Skerry` | The app: notch panel, session list, approval card, terminal jump, keyboard shortcuts, settings and Doctor window. |
| `Tests/SkerryCoreTests` | Swift Testing suite for the core. |

## Licence

MIT. See [LICENSE](LICENSE).

## Note for contributors

Views keep state as `State<T>` storage instead of the `@State` attribute. In the macOS 27 SDK `@State` is a macro, and its plugin ships only with Xcode; the explicit form builds with the Command Line Tools too.

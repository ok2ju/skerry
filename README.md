# Skerry

A native macOS app that sits in the notch and shows what your local AI coding agent sessions are doing. Approve or deny a permission request and answer a question the agent asks without switching windows; click a session to bring its terminal to the front.

A session asks to run a command. The card shows the whole request, including the fields beside the command:

<img src="docs/screenshots/4-open-approve-command.png" width="560" alt="Open island with an approval card for a command: Deny, Allow, Answer in terminal">

A file change shows the path and a line diff of the text taken out against the text put in:

<img src="docs/screenshots/5-open-approve-edit.png" width="560" alt="Open island with an approval card for a file edit, asked by a subagent: two lines put in, shown on green between unchanged lines">

A question from Claude Code is answered with a click on one of its options:

<img src="docs/screenshots/6-open-ask.png" width="560" alt="Open island with a question card: Claude asks which branch to target, with three options and Answer in terminal">

The open island lists every session with its agent, its terminal, how long it has been in its present state, your last prompt, and what it is doing:

<img src="docs/screenshots/3-open.png" width="560" alt="Open island listing two running sessions and one finished session, each with tags for the agent and the terminal">

A small dot beside a session's light means that its subagents are at work. A session whose main turn ended keeps the running light until the last of them stops:

<img src="docs/screenshots/7-open-subagents.png" width="560" alt="Open island with two running sessions whose lights carry a small dot: one waits for 2 subagents, one runs with 1 subagent">

<img src="docs/screenshots/8-collapsed-subagents.png" width="560" alt="Closed island whose running light carries the small subagent dot">

Closed, it stays in the notch and says when a session finishes:

<img src="docs/screenshots/2-collapsed-finished-note.png" width="560" alt="Closed island showing a note that the parser session finished">

The pictures are drawn by snapshot mode from sample sessions (see [Build and run from source](#build-and-run-from-source)). The tan fill stands in for the menu bar and the wallpaper.

Status: milestones 1 to 6. Milestones 1 to 4 cover Claude Code, Codex, Cursor, and OpenCode. Most of milestone 2 was built where no window can be shown, so it compiles and its logic is tested, but it has not been seen on a real screen. Codex support (milestone 3) was written from OpenAI's documentation and has not yet been run against a real Codex. Cursor and OpenCode support (milestone 4) was written from their vendors' documentation and has not yet been run against a real Cursor or OpenCode. Milestone 5 (distribution) is a Homebrew formula that builds Skerry from source, and a "Check for updates" button; the formula has been installed and run from a local tap, release 0.1.0 and the tap repository are published, and the release has been installed with Homebrew on one Mac ([docs/release.md](docs/release.md) says exactly what has run). Milestone 6 (tags, the tool a session is using, the line diff, and the question card) was drawn with snapshot mode and has not yet been seen on a real screen or run against a real agent. See [docs/spec.md](docs/spec.md) for the design, the hard rules, and what is still unverified.

## What it promises

- Event-driven only. No polling of processes, git, or transcript folders.
- The hook never delays or breaks the agent: if Skerry is not running, the agent behaves as if Skerry were not installed.
- Skerry never writes into a file you own (`settings.json`, `hooks.json`, `config.toml`, `opencode.json`). For Claude Code and Codex, hooks ship as a plugin installed by that agent's own command-line tool. For OpenCode, Skerry writes one plugin file of its own into OpenCode's plugin folder. For Cursor, which reads hooks only from your own `~/.cursor/hooks.json`, Skerry shows you the lines and you add them. Each of these happens only when you click that agent's button.
- It never takes keyboard focus and never moves the pointer.
- "Remove everything" removes the plugins and every file Skerry created. The lines you added to Cursor's hooks file are yours to delete.

## Install

Skerry is installed in two ways only: with Homebrew, or built from source (next section). Homebrew builds it from source as well, on your Mac, so both need macOS 14 or later and Swift 6. The Command Line Tools are enough (`xcode-select --install`); Xcode is not needed. Nothing prebuilt is published.

```sh
brew tap ok2ju/tap
brew install ok2ju/tap/skerry
brew services start skerry      # now and at each login; or run `skerry` in a terminal
```

Release 0.1.0 is the first. It has been installed this way on one Mac so far.

Update with `brew upgrade skerry`, then `brew services restart skerry`.

Before you uninstall, click "Remove everything" in Skerry's settings: Homebrew removes the two programs only, and cannot remove the plugins that Claude Code and Codex recorded or the files Skerry created. Then `brew services stop skerry` and `brew uninstall skerry`.

## Build and run from source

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

The pictures at the top of this file are five of those files, copied into `docs/screenshots/`. Draw and copy them again when the look changes.

Run `swift build` before `swift run Skerry`: the app copies the `skerry-hook` binary that sits next to it into its plugin. Homebrew installs the two side by side in its `bin` folder.

`swift run Skerry --version` prints the version and exits.

On first launch a window lists what installing does. There is one Install button per agent.

- **Install Claude Code plugin**, then restart running Claude Code sessions (or run `/reload-plugins` in them).
- **Install Codex plugin**, then start a new Codex session, run `/hooks` in it, and trust the Skerry hooks. Codex does not run a plugin's hooks until you have done this, and Skerry cannot do it for you.
- **Install OpenCode plugin** writes `~/.config/opencode/plugins/skerry.js`. OpenCode loads plugins from that folder by itself.
- **Copy Cursor hooks** puts four hook entries on the clipboard. Save them as `~/.cursor/hooks.json`, or add them to the `hooks` object of the file you already have. Then click "Check again": Doctor reads the file and says whether the entries are there.

## Rows, cards, and questions

- A row shows the session's light and title, a tag for the agent, a tag for the terminal app, and how long the session has been in its present state. Under that: your last prompt, and a state line. For a running session the state line names the tool in use ("Editing redirect.ts"); for a finished one it shows the agent's last words. A session whose main turn ended while its subagents still work is not finished: it keeps the running light and reads "Waiting for 2 subagents" until the last one stops. While subagents work, the light carries a small dot at its upper right. With the pointer on a row it says "click to jump".
- The tool in use comes from a `PreToolUse` hook, for Claude Code and Codex. It runs one short program per tool call, in the background: the agent does not wait for it. A plugin installed by an earlier version does not have this hook, and Skerry's Install button is off while a plugin is installed. To get the hook, run `claude plugin uninstall skerry@skerry` and click **Install Claude Code plugin** again; for Codex run `codex plugin remove skerry@skerry`, click **Install Codex plugin**, and trust the hooks again with `/hooks`.
- A file change shows as a line diff, computed from the two texts the agent sent. Skerry does not read your files, so the diff has no line numbers.
- When Claude Code asks a question (`AskUserQuestion`), the card shows the options and a click answers. This works for one question with one choice. Several questions, several choices, and an answer of your own go to the terminal with **Answer in terminal**. Claude Code's documentation gives the shape of the answer but does not say that the question reaches Skerry's hook, so this card has not been confirmed against a real session; if it never shows, the question is asked in the terminal as before.
- Not included: a usage line for the 5-hour and 7-day limits. Claude Code gives those numbers only to a status line command in your own settings, and Skerry does not write into files you own.

## Codex

Codex sessions share the island with Claude Code sessions: idle, running, needs approval, finished, the subagent count, and the jump to the terminal. What differs comes from Codex itself:

- While a request waits for your answer in the island, Codex does not show its own prompt; it shows "Waiting for your answer in Skerry". **Answer in terminal** brings Codex's prompt up. If the island cannot be seen (a full-screen app is in front) or you are already looking at that terminal tab, Skerry hands the request back at once and Codex asks in the terminal as usual.
- A card that nobody answers goes away after 10 minutes, when Codex stops waiting for the hook.
- Codex reports no failed turns, no "needs input", and no session title, so a Codex row is named after its folder and never shows those two states.
- After a Skerry update, Codex keeps running its own copy of the hook. To refresh it, use "Remove everything" and install again; Codex then asks you to review the hooks again.

## Cursor

Cursor's documentation now lives at docs.grok.com and calls the product Grok Build; the hooks file is still `~/.cursor/hooks.json`. Cursor sessions show as idle, running, finished, or failed, and a click on a row brings Cursor to the front. What Cursor's hooks do not allow:

- No approval card. Cursor has no event for its own permission prompt. Its only permission hooks run before every shell command, whether or not Cursor would ask, so a card there would stop commands you have already allowed. While Cursor waits for your answer, its row shows "running".
- No "needs input", no subagent count, and no session title. A Cursor row is named after its folder.
- Skerry's four entries run a small program at the start and end of a session and of a turn. Sending a prompt waits for it: a few milliseconds, and at most 0.6 seconds if Skerry is not answering.
- The terminal program `grok` (Grok Build's Terminal UI) has its own hooks and is not supported yet.

## OpenCode

OpenCode sessions (OpenCode V2) show as running, needs approval, finished, or failed, with the approval card. A session appears at its first prompt. What differs comes from OpenCode itself:

- A card appears only when OpenCode's permission rules say "ask". While it waits, OpenCode does not show its own prompt. **Answer in terminal** brings it up, a hidden island hands the request back at once, and the plugin stops waiting after 10 minutes.
- OpenCode runs plugins in one background server shared by all your terminals, so Skerry does not know which tab a session is in. A click on a row brings the app that started that server to the front; there is no tab jump and no "stay closed while you are looking".
- No "needs input", no subagent count, and no session title. A subagent may show as a row of its own.
- A row leaves when the session is deleted or archived in OpenCode, when OpenCode's server exits, or by "×" and the 30 minute rule.

## Settings

In the menu bar item, under "Settings and Doctor…":

| Setting | Default | What it does |
|---|---|---|
| Open when the pointer rests on the island | on | Hover opens the island. A click always works. |
| Show a short note when a session finishes | on | One line under the notch for 3 seconds. |
| Stay closed while you are looking at the session's terminal | on | No card and no note for the tab you already have in front. Works in Ghostty, iTerm2, and Terminal.app, with or without tmux. macOS asks once for permission to control the terminal. |
| Hide over full-screen apps | on | The island is not shown in a full-screen app's Space. |
| Remove finished sessions from the list after 30 minutes | on | The row goes; the session is untouched and returns at its next event. Failed rows stay until you remove them with "×". |
| Allow and deny from the keyboard | off | Control-Option-Command-Return allows and Control-Option-Command-Escape denies the card that shows these keys on its buttons. On a question card, Control-Option-Command-1 to 4 choose an option. They work only while that card is open on screen. |

A click on a row brings its terminal to the front: the exact tab in Ghostty, iTerm2, and Terminal.app, the exact pane in tmux, and the app only for VS Code and its forks, for Cursor sessions, and for OpenCode sessions.

## Updates

Skerry does not update itself and does not look for updates on its own. In the settings window, **Check for updates** sends one request to GitHub (`api.github.com`, the latest release of this repository) when you click it, and says whether a newer version exists. It sends no credentials and nothing about you or your sessions, and it downloads and installs nothing. It is the only network request Skerry makes. If the check fails, the line next to the button says so and nothing else happens.

Update the way you installed: `brew upgrade skerry`, or `git pull` and a new build.

## Releasing

[docs/release.md](docs/release.md) is the guide: how to try the formula in a local tap, the one-time setup of the tap repository, and the steps of a release. In short: set the version in `AppVersion.current` (`Sources/SkerryCore/Update.swift`), tag `v<version>`, publish a GitHub release for the tag, and write the tag archive's address and SHA-256 into `Formula/skerry.rb` here and in the tap. Nothing is built, signed, or uploaded by hand, and there is no release script.

## Layout

| Path | Role |
|---|---|
| `Sources/SkerryCore` | Envelope types, the list of agents (`Agent.swift`), one payload decoder per agent with its plugin or hook lines (`Claude.swift`, `Codex.swift`, `Cursor.swift`, `OpenCode.swift`), the shared session state reducer, bridge socket, the version and the update check's logic (`Update.swift`). No AppKit. |
| `Sources/skerry-hook` | The executable the agents' hooks run (`skerry-hook claude`, `codex`, `cursor`, `opencode`; for OpenCode it is started by Skerry's plugin). Forwards one event; waits for a decision only on permission requests. |
| `Sources/Skerry` | The app: notch panel, session list, approval card, question card, terminal jump, keyboard shortcuts, settings and Doctor window. |
| `Tests/SkerryCoreTests` | Swift Testing suite for the core. |
| `Formula/skerry.rb` | The Homebrew formula, to be copied into the tap repository. Its `url` and `sha256` are changed at each release. |
| `docs/release.md` | How to make a release. |
| `docs/screenshots` | The README's pictures, drawn by snapshot mode. |

## Licence

MIT. See [LICENSE](LICENSE).

## Note for contributors

Views keep state as `State<T>` storage instead of the `@State` attribute. In the macOS 27 SDK `@State` is a macro, and its plugin ships only with Xcode; the explicit form builds with the Command Line Tools too.

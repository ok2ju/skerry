# Skerry: specification

Status: milestone 1 runs against real Claude Code sessions (confirmed 2026-12-30: island, approval card, Allow, Deny, Answer in terminal, session removal on exit). Milestone 2 is implemented and compiles. Open on hover and the open and close animation were confirmed on screen (2026-12-30). Nothing else in milestone 2 has been seen on a real screen: the tab jumps, the finished note, staying closed for a watched session, hiding over full-screen apps, dismissal, auto-archive, and the keyboard shortcuts were built in a sandbox that cannot show a window or run an agent. Milestone 3 (Codex) is implemented and compiles; it was written from OpenAI's documentation alone and has never received an event from a real Codex session (4.9). Milestone 4 (Cursor and OpenCode) is implemented and compiles; it was written from the two vendors' documentation alone and has never received an event from a real Cursor or OpenCode session (4.10, 4.11). Milestone 5 (distribution) is delivered as a release script, a Homebrew cask file, and an on-request update check (4.12). In the build sandbox the app bundle was assembled from already-built binaries, signed ad hoc with the hardened runtime, and verified; nothing was built with `swift build`, signed with a Developer ID, sent to Apple, published, or installed with Homebrew, and the bundled app was never launched. Section 9 lists what is still unverified.

## 1. Goal

Skerry is a native macOS app that sits in the notch (or at the top centre of a display without a notch) and shows the state of local AI coding agent sessions. It lets the user approve or deny a permission request without switching windows, and it brings the right terminal or editor to the front on click.

## 2. Hard rules

These come from the failure reports against the upstream project. A change that breaks one of them is a bug.

1. **Event-driven only.** No timers that run `ps`, `lsof`, `git`, or scan transcript folders. State changes only when a hook event arrives or a watched process exits.
2. **The hook never delays or breaks the agent.** If Skerry is not running, is slow, or crashes, the hook exits 0 with empty output and the agent behaves as if Skerry were not installed.
3. **No edits to hook sections of agent configuration.** Skerry never writes into a file the user owns. Claude Code and Codex hooks ship as plugins, installed by each agent's own command-line tool. OpenCode gets one plugin file that belongs to Skerry alone, placed in OpenCode's documented plugin folder on an explicit click (4.11). Cursor reads user hooks only from the user's own hooks file, so Skerry shows the lines and the user adds them; Skerry only reads that file (4.10). A hook the user removed is never reinstalled without a new explicit action. Skerry never approves its own hooks on the user's behalf (4.9).
4. **Never take keyboard focus, never move the pointer.**
5. **Never open a new terminal window on jump-back.** If the exact tab is unknown, activate the owning app.
6. **No control ships unless it works.**
7. **Budget:** under 1% CPU and under 150 MB memory with ten idle sessions; no animation timers while collapsed.

## 3. Scope

| Milestone | Content |
|---|---|
| M0 | Toolchain works; real hook payloads captured (section 9). |
| M1 | Claude Code only. Hook CLI, bridge socket, session state, notch overlay, approval card, app-level jump-back, plugin install and removal, Doctor page. |
| M2 | Done: tmux pane jump; tab jump for Ghostty, iTerm2, and Terminal.app; visual design (4.8); open on hover; finished note; richer rows and approval cards; staying closed for a watched session; hide over full-screen apps; dismiss; auto-archive; keyboard shortcuts for allow and deny. Deferred: exact window or terminal jump for the VS Code family (4.7 says why). |
| M3 | Done (4.9): Codex sessions in the island (idle, running, needs approval, finished), subagent count, jump-back, approval card with Allow, Deny, and Answer in terminal; a Codex plugin installed and removed with the `codex` command-line tool; Doctor and the settings window per agent. Limits set by Codex's events: no "failed" and no "needs input" state, no session title. Not tested against a real Codex. |
| M4 | Done, not tested against the real products. Cursor (4.10): sessions in the island (idle, running, finished, failed) and the jump to the app; the hook lines are shown for the user to add to `~/.cursor/hooks.json`, and Doctor reads that file. No approval card, no "needs approval", no "needs input", no subagent count, no title: Cursor documents no event for its own permission prompt. OpenCode (4.11): sessions in the island (running, needs approval, finished, failed), the approval card with Allow, Deny, and Answer in terminal, and the jump to the app; one plugin file written and deleted by Skerry. No "needs input", no subagent count, no title, no tab jump. Deferred: the Grok Build Terminal UI (`grok`), which has its own hook folder and events (4.10 says what is known); exact window jump for Cursor (4.7). |
| M5 | Done as far as it can be without an Apple Developer identity, a tap repository, and a published release (4.12): one script that builds, bundles, signs, notarizes, and packages `Skerry.app`; the Homebrew cask file, kept in this repository; an on-request "Check for updates" that compares against the latest GitHub release and installs nothing; the release guide (`docs/release.md`). Run here: bundling, an ad-hoc signature, the archive, and the cask fill. Never run: the release build, Developer ID signing, notarization, stapling, the Gatekeeper check, publishing the release and the tap, any `brew` command, and the update check against a real release. Not built: an app icon, continuous integration, automatic update checks, in-app download or install. |

Out of scope: iOS and Watch apps, status line takeover, replying to the agent from the island, usage dashboards, remote (SSH) agents, agents and terminals outside the lists above, automatic approval rules.

Each agent's hook interface was read from its vendor's documentation at the start of its milestone: Codex in M3 (4.9), Cursor and OpenCode in M4 (4.10, 4.11). Those sections record what the documentation says and which page says it (section 8).

## 4. Architecture

One Swift package, macOS 14 or later, no third-party dependencies.

| Target | Kind | Role |
|---|---|---|
| `SkerryCore` | library | Envelope types, the list of agents, one payload decoder per agent, the shared session state reducer, bridge server, plugin file generation. No AppKit. |
| `skerry-hook` | executable | Invoked by the agent's hook. Reads stdin, forwards one envelope, optionally waits for a decision. |
| `Skerry` | executable (app) | AppKit panel with SwiftUI content, settings, Doctor page. |

```
Claude Code ─┐
Codex ───────┤
Cursor ──────┼─hook──▶ skerry-hook ──Unix socket──▶ BridgeServer ──▶ SessionStore ──▶ notch UI
OpenCode ────┘             ▲                             │
  (through its plugin)     └──── decision (one line) ◀───┘   (permission requests only)
```

Agents are a closed list (`Agent`: `claude`, `codex`, `cursor`, `opencode`). Each agent has its own payload decoder, which turns a raw hook payload into the shared `SessionEvent`; everything after that (reducer, list, cards, jump) is the same code for every agent. What differs per agent is written as a `switch` over `Agent`, so the compiler names every place a new agent has to be handled: payload decoding, which payload waits for a decision, the hook's output, which ancestor process is the agent, whether the hook's terminal is the session's terminal, where its command-line tool is looked for, and how the integration is installed, found, and removed.

### 4.1 Files Skerry owns

Everything lives under `~/Library/Application Support/Skerry/`:

- `bridge.sock`: Unix domain socket. Directory mode 0700, socket mode 0600.
- `marketplace/.claude-plugin/marketplace.json`: local directory marketplace named `skerry`.
- `marketplace/plugins/skerry/.claude-plugin/plugin.json`, `hooks/hooks.json`, `bin/skerry-hook`: the plugin. The hook binary is copied into the plugin, so hook commands do not depend on where `Skerry.app` is. The app refreshes the copy at launch when its version differs.
- `codex-marketplace/.agents/plugins/marketplace.json`: local marketplace root for Codex, also named `skerry`.
- `codex-marketplace/plugins/skerry/.codex-plugin/plugin.json`, `hooks/hooks.json`, `bin/skerry-hook`: the Codex plugin, with its own copy of the hook binary (4.9). The two agents get separate folders so that neither tool reads a manifest written for the other.
- `cursor/bin/skerry-hook` and `opencode/bin/skerry-hook`: one copy of the hook binary for each of these agents, refreshed at launch like the others. Cursor's hook lines and OpenCode's plugin file name these paths.

One file of Skerry's lives outside that folder:

- `~/.config/opencode/plugins/skerry.js`: the OpenCode plugin (4.11). OpenCode loads every `.js` file in that folder, so the file has to be there. Skerry creates it (and the `plugins` folder, if missing) only when the user clicks "Install OpenCode plugin", never rewrites it on its own, and deletes it on "Remove everything". Skerry touches nothing else under `~/.config/opencode`.

Skerry writes no other file. It reads one file it does not own, `~/.cursor/hooks.json`, and only so that Doctor can say whether the user has added Skerry's lines (4.10). Its settings (six on/off choices, 4.7) are kept by the macOS user defaults system, and "Remove everything" does not clear them. Run from the app bundle, their domain is the bundle identifier, `io.github.ok2ju.skerry` (4.12); the cask's `zap` removes that domain's file. Installing the plugin makes the `claude` CLI add two entries to the user's Claude settings (`enabledPlugins`, `extraKnownMarketplaces`) and its own records under `~/.claude/plugins/`; the first-run screen states this before the user confirms. Installing the Codex plugin makes the `codex` CLI record the marketplace and the plugin in Codex's own configuration (`~/.codex/config.toml`) and copy the plugin to `~/.codex/plugins/cache/skerry/skerry/local/`; the screen states this too. Skerry itself writes nothing under `~/.claude` or `~/.codex` and reads no configuration file there.

### 4.2 Hook registration (Claude Code)

`hooks/hooks.json` registers one command, `"${CLAUDE_PLUGIN_ROOT}/bin/skerry-hook" claude`, for these events:

| Event | Mode | Purpose |
|---|---|---|
| `SessionStart` | async | Create or resume the session. |
| `UserPromptSubmit` | async | State `running`; carries `session_title`. |
| `PermissionRequest` | blocking, `timeout` 86400 | Approval card. |
| `Notification` | async, matcher `elicitation_dialog\|agent_needs_input` | Agent needs input. Filtering by matcher means the app does not depend on the payload's field names. `idle_prompt` is left out: it would turn every finished turn into "needs you". |
| `Stop`, `StopFailure`, `Interrupt` | async | Turn ended. |
| `SubagentStart`, `SubagentStop` | async | Subagent count on the parent session. |
| `SessionEnd` | async | Remove the session. |

`PreToolUse` and `PostToolUse` are deliberately not registered: they would start a process on every tool call for a display detail.

Install and removal run the documented CLI and nothing else:

```
claude plugin marketplace add "<support dir>/marketplace"
claude plugin install skerry@skerry --scope user
claude plugin uninstall skerry@skerry
claude plugin marketplace remove skerry
```

"Remove everything" runs the last two commands and deletes the support directory.

### 4.3 Bridge protocol

Newline-delimited JSON over the Unix socket, UTF-8. One connection per hook invocation.

Hook to app, exactly one line:

```json
{"v":1,"agent":"claude","pid":4242,"terminal":{"bundleID":"com.mitchellh.ghostty","termProgram":"ghostty","tty":"/dev/ttys003","tmuxPane":"%3","itermSession":"w0t1p0:…"},"payload":{ …raw hook stdin, unchanged… }}
```

- `agent` is `claude`, `codex`, `cursor`, or `opencode`: the first argument of `skerry-hook`. With any other name the hook forwards nothing and exits 0.
- `pid` is the agent process: the nearest ancestor of the hook (at most six levels up) that looks like the agent. For `claude`: the executable path contains `claude` or ends in `/node`. For `codex`: the executable's file name starts with `codex`. For `opencode`: the file name starts with `opencode`; this is OpenCode's server, which runs the plugin. For `cursor`: never, because the documentation names no process and a helper process of a desktop app can end while its sessions go on. It is omitted when none matches. The app ends a session when this process exits, so a wrong guess would drop a live session, while an omitted `pid` only costs crash detection.
- `terminal` fields are read from the hook's inherited environment (`__CFBundleIdentifier`, `TERM_PROGRAM`, `TMUX_PANE`, `ITERM_SESSION_ID`, and the socket path from `TMUX` as `tmuxSocket`) and from the agent process's controlling terminal. Every field is optional. For `cursor` and `opencode` only `bundleID` is sent: their hooks are started by a desktop app or by a server that every terminal shares, so a tty or tmux pane found there would belong to some other tab (4.10, 4.11).
- The raw payload is decoded in `SkerryCore`, not in the hook, so the hook binary rarely changes.

App to hook, only for a payload that asks for a decision (`hook_event_name` `PermissionRequest` for Claude Code and Codex, `type` `permission.evaluate` for OpenCode, never for Cursor), at most one line:

```json
{"decision":"allow"}
{"decision":"deny","message":"Denied from Skerry"}
{"decision":"passthrough"}
```

The hook maps this to the agent's documented output. Claude Code and Codex document the same shape for `PermissionRequest`:

- allow: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`
- deny: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"…"}}}`
- passthrough, closed connection, malformed reply, or any error: empty stdout, exit 0.

For OpenCode the reader is Skerry's own plugin, so the shape is Skerry's: `{"effect":"allow"}`, `{"effect":"deny","message":"…"}`, or empty stdout (4.11). For Cursor there is no decision; the hook prints a fixed line that depends only on the event, whether or not the app could be reached (4.10).

A closed connection means "request withdrawn" in both directions. If the hook process dies (Claude Code cancelled it, the user answered in the terminal, the session ended), the app removes the card. If the app quits, the hook exits silently.

### 4.4 Hook CLI behaviour

- Connect timeout 300 ms. Write timeout 300 ms. On failure: exit 0, empty stdout.
- Async events: write the line, close, exit. No read.
- `PermissionRequest`: write, then block on read until a reply line or end of file.
- Ignores `SIGPIPE`. Never writes to stderr in normal operation. Always exits 0.
- stdin that is not JSON, or is larger than 4 MB, is not forwarded (exit 0).
- For Cursor the hook prints one fixed line per event after forwarding, whether or not the app could be reached (4.10). For every other agent it prints only a decision.

### 4.5 Bridge server behaviour

- Non-blocking accept and per-connection I/O on a dispatch queue. A client that stops reading or writing cannot stall other connections.
- A line longer than 8 MB, or a line that is not an envelope, closes that connection.
- One line per connection; anything after it is ignored.
- A reply is one non-blocking write followed by a close.
- At start: if `bridge.sock` exists and a connect succeeds, another Skerry is running and this one quits. Otherwise the stale file is removed.

### 4.6 Session state

A session is keyed by `(agent, session_id)`. `SessionStore` is the single owner; the reducer is a pure function `(Session?, Event) -> Session?`.

| State | Entered on | Attention level |
|---|---|---|
| `idle` | `SessionStart`, `Interrupt` | none |
| `running` | `UserPromptSubmit` | none |
| `needsApproval` | `PermissionRequest` while at least one request is pending | needs you: island expands and stays open |
| `needsInput` | `Notification` of an input-needed type | needs you |
| `done` | `Stop` | quiet badge, no expansion |
| `failed` | `StopFailure` | quiet badge |

- A session leaves the list on `SessionEnd` or when its `pid` exits. Process exit is observed with a kernel process source per PID, not by polling.
- A finished row can also leave the list by dismissal or auto-archive (4.7). That removes the row only: the agent session is not ended, and its next event creates the row again.
- An event for an unknown session creates it. Sessions that started before Skerry appear at their next event; Skerry does not scan the disk for them.
- Events carrying `agent_id` belong to a subagent and share the parent's `session_id`. They never become a separate row and never change the main turn's state. They update the parent's subagent count, and a subagent permission request shows on the parent with the `agent_type` as a label. If the parent is not yet known, the event creates it, so a subagent's permission request is never lost.
- `SessionStart` makes a session `idle` only when it is new: the event also fires after compaction in the middle of a turn. Only `SessionStart` may move a session to another process or terminal (resume).
- Rows are ordered by attention level, then by creation time, so a row moves only when its level changes.
- Title: `session_title` when present, else the last component of `cwd`. `cwd` is the secondary line.
- Several pending permission requests per session are allowed (parallel tool calls); each is its own card and its own connection.

### 4.7 User interface

- One borderless, non-activating `NSPanel` above the menu bar, on all Spaces, that cannot become key or main.
- Geometry comes from `NSScreen.safeAreaInsets` and `auxiliaryTopLeftArea` / `auxiliaryTopRightArea`. Without a notch: a small pill at the top centre. Recomputed on screen-parameter changes. M1 shows it on the display that has a notch when there is one, else the main display.
- The panel is sized to its measured content. Heights are never estimated.
- No sessions: nothing is drawn and the panel ignores the mouse.
- Collapsed: black shape matching the notch, with the light of the most urgent session on the left and the count of sessions that need the user on the right.
- Expanded (by click, by hover, or automatically when a session needs the user): session list sorted needs-you first, then running, then finished, then idle. Each row: title, folder, state, subagent count. Click a row to jump back. It collapses on a click anywhere else and when the last request is resolved.
- Approval card: tool name; the full command, or the file path, or the input as formatted JSON, scrollable. Buttons: Allow, Deny, Answer in terminal. The island cannot be collapsed while a session needs the user.
- Jump-back, app level: ask the workspace to open the already-running app whose bundle identifier was captured for the session, which brings it to the front. If none was captured or it is not running, do nothing; the row says "terminal unknown".
- Jump-back inside tmux: before activating the app, run `tmux -S <socket> select-window -t <pane> ; select-pane -t <pane> ; switch-client -t <pane>`. Per tmux(1), `switch-client -t` with a pane target changes session, window and pane; the two selects still apply when no client is attached. The client is the one with the highest `#{client_activity}` from `tmux list-clients`, named with `-c`. The pane id must match `%<digits>` and the command runs without a shell.
- Jump-back to a tab: `osascript` asks the terminal to show the tab whose tty is the session's. The tty is the agent process's controlling terminal, or inside tmux the chosen client's tty. It must match `/dev/<letters and digits>` and is passed as a script argument, never placed in the script text. Each script is a constant. It has a 3 s timeout and runs off the main thread. It runs only when the terminal app is already running, because addressing an app that is not running would launch it. No script contains a command that creates a window or a tab. macOS asks once per terminal for permission to control it. A failed step is written to the Doctor log, and the app-level jump has already happened by then.

| Terminal | Bundle identifier | What the script does | Source |
|---|---|---|---|
| Ghostty | `com.mitchellh.ghostty` | `focus (first terminal whose tty is <tty>)` | `Ghostty.sdef`, version 1.4.0 |
| iTerm2 | `com.googlecode.iterm2` | Walks `windows`, `tabs`, `sessions`; on the session whose `tty` matches, `select` on the session, the tab, and the window | iTerm2 scripting documentation |
| Terminal.app | `com.apple.Terminal` | Walks `windows` and `tabs`; on the tab whose `tty` matches, sets `selected` of the tab and `frontmost` of the window to true | `Terminal.sdef` |

- A session whose hook does not run in a terminal (Cursor's agent in the desktop app, OpenCode's plugin in its server) has a bundle identifier at most, no tty and no tmux pane. Its jump is the app-level jump, and it is never treated as watched.
- VS Code family (VS Code, Cursor, and other forks): app-level jump only. VS Code's documentation offers `code <folder>`, `code -r`, and `vscode://file/<path>`. It does not say that any of them focuses an existing window without opening one, `-r` replaces what the last active window shows, and nothing in it addresses an integrated terminal. A session's folder is often not the folder a window has open, so each of these could open a new window (hard rule 5). Deferred until there is a documented way.
- Staying closed for a watched session: when a session needs the user, or its turn ends, the island does not open and the finished note does not show if the user is already looking at that session. The collapsed island still shows the amber light and the count, and a click or hover opens it as usual. "Looking at" has to be certain, otherwise the island behaves as before:
  - the session's terminal app is the frontmost app, and
  - that terminal is Ghostty, iTerm2, or Terminal.app, and the tty of its front tab equals the session's tty. The front tab is read with one `osascript` call per event (Ghostty: `tty of focused terminal of selected tab of front window`; iTerm2: `tty of current session of current window`; Terminal.app: `tty of selected tab of front window`), and
  - inside tmux, the session's pane is the active pane of a window that a client is viewing, and the front tab's tty is one of those clients. One call: `tmux -S <socket> display-message -p -t <pane> '#{pane_active} #{window_active_clients_list}'`.
  - The check runs only when the terminal app is frontmost, so it costs nothing otherwise. A failed or unparseable answer counts as "not looking". VS Code family and unknown terminals are never treated as watched. The first check can bring up the macOS permission question for controlling the terminal; until it is answered (3 s at most) the island waits, then opens.
  - Setting: "Stay closed while you are looking at the session's terminal" (default on).
- Hide over full-screen apps: the panel leaves `fullScreenAuxiliary` out of its collection behaviour, so macOS does not place it in a full-screen app's Space. Nothing is detected or polled. While hidden, the island shows nothing, including approval cards; the terminal's own prompt is unaffected. Setting: "Hide over full-screen apps" (default on). Turning it off puts `fullScreenAuxiliary` back.
- Dismiss: a finished or failed row has a small "×" button that removes the row. Rows in other states have no such button. Removing a quiet row, by dismissal, auto-archive, or the session ending, does not close an open island unless it was the last row.
- Auto-archive: a finished row removes itself 30 minutes after its turn ended, if the session has had no new turn and no pending request since. One delayed action per finished turn; nothing repeats. Failed rows stay until dismissed, so a failure is not lost unseen. Setting: "Remove finished sessions from the list after 30 minutes" (default on).
- Keyboard shortcuts: Control-Option-Command-Return allows and Control-Option-Command-Escape denies. Off by default. Setting: "Allow and deny from the keyboard".
  - The panel never takes keyboard focus. The two combinations are registered with `RegisterEventHotKey` (Carbon), which delivers a system-wide key combination to the app whatever app has focus. Watching key events with `NSEvent.addGlobalMonitorForEvents` was rejected: Apple documents that it needs the Accessibility permission and cannot stop the key from also reaching the focused app.
  - The combinations are registered only while a shortcut can act, so they stay available to other apps the rest of the time.
  - A shortcut answers one request, the target: the top card when the island opens. The target stays the target until it is resolved, so a request that arrives later never takes its place. The target card shows the two combinations under its buttons; no other card does.
  - A shortcut does nothing unless all of these hold: the setting is on, the island is open, the panel is on the active Space and visible on screen (`isOnActiveSpace` and its occlusion state), and the target has been the target for at least 1 s. The last rule covers a card that disappears (answered in the terminal, withdrawn) at the moment the user presses the keys: the next card cannot be allowed by that press.
  - Return and Escape are far apart on the keyboard and do not depend on the keyboard layout. The combinations are fixed.
  - If registration fails, the reason goes to the Doctor log, no card shows the combinations, and the buttons still work.
- Open on hover: the pointer resting on the island for 0.06 s opens it; leaving for 0.3 s closes it unless a session needs the user. A click on the island's header closes it and hover stays disarmed until the pointer leaves. Setting: "Open when the pointer rests on the island" (default on). Click always works.
- Finished note: when a turn ends or fails and the island is collapsed, a note shows for 3 s: the header's light becomes that session's light (green disc or red cross), and its title and "finished" or "failed" follow. The island shows one light at a time, never the most urgent session's light and the note's together. The note is one row and adds no line. Beside a notch it goes around the notch, because the notch covers the middle of the row: light and title on the left, "finished" or "failed" on the right, both next to the notch. The two sides are equally wide, so the gap stays over the notch; the island widens sideways and covers part of the menu bar for those 3 s. A title wider than 160 pt is cut short. When a session needs the user, the count follows the word on the right. Without a notch the words sit next to the light and the pill widens to hold them. One delayed dismissal, no repeating timer. Setting: "Show a short note when a session finishes" (default on).
- Rows show the last prompt while a session runs and the agent's last message once it stops (first line only), else the folder. Finished and failed rows show the clock time, not a relative time, so nothing has to tick.
- Approval cards name the action in the user's words ("Run command", "Edit file", "Write file", "Read file", "Fetch page", "Search the web"; other tools by name), show the agent's own one-line reason when given, and for file changes list the text taken out and put in (first 4000 characters of each, first 80 lines shown).
- Motion: the island is one black container (spring, response 0.3, damping 0.82). The header is always in it; opening inserts the session list below, and the container's background and outline animate from the old bounds to the new ones while the list fades in. Nothing is swapped, so the desktop never shows through. Once open, the header's light and count fade out, because each row carries its own light. Nothing animates on its own. With Reduce Motion on, the change is a 0.12 s ease. The panel grows at once to the final size, plus 8 pt of room for the spring's overshoot, and shrinks 0.4 s after a close.
- Sizes come from one layout pass. No view measures itself and feeds the result back into state: that caused the island to grow in visible steps. Content taller than its limit (560 pt for the list, 170 pt for a card's text) scrolls; the choice between plain and scrolling content is made by the layout, not by a measurement.
- Without a notch, the collapsed island shows only the light, centred, unless a session needs the user or the finished note is showing.
- Snapshot mode: `Skerry --snapshot <folder>` draws the island with sample sessions into PNG files and exits. It needs no display. It shows the still states only (collapsed, finished note, open, approval cards, with and without a notch); motion and scrolling content cannot be drawn this way.
- Row summaries skip blank lines and lines that start with `<` (injected markup), and show the first remaining line.
- Sessions of every agent share one list. A row's tooltip starts with the agent's name ("Claude Code", "Codex", "Cursor", "OpenCode"); nothing else in the row depends on the agent.

### 4.8 Visual design

Subject: a skerry is a small rock in the sea, often carrying a light. Skerry keeps watch on agents and shows a light for each.

- **Colour means state and nothing else.** State colours are those of navigation lights. Controls are monochrome, so a coloured mark is never a button.

| Token | Value | Use |
|---|---|---|
| Notch black | `#000000` | Island body. Must match the hardware notch. |
| Deck | `#16212B` | Raised surface for a session that needs the user. |
| Chalk | `#EDF2F4` | Text; the "running" light; primary button fill. |
| Fog | `#8B9BA5` | Secondary text; "idle". |
| Amber | `#FFB224` | Needs the user. |
| Green | `#2FD08A` | Finished. |
| Red | `#FF5D52` | Failed; text taken out of a file. |

- **Each state has its own shape as well as its colour**, so state does not depend on colour vision: amber diamond (needs you), white ring (running), green disc (finished), red cross (failed), small grey dot (idle).
- **Only what needs you is raised.** Quiet sessions are flat lines on the black. A session that needs the user sits on the deck surface. The exact text being approved sits in a well cut back to black.
- **Type:** Avenir Next (Medium and Demi Bold, both shipped with macOS) for words; the system monospace for commands, paths and file text, because they are code. Sizes 11.5, 12, 12.5, 13.5.
- **Shape:** the island flares 7 pt at the shoulders where it meets the screen edge and is rounded at the bottom (9 pt collapsed, 24 pt open), so it reads as part of the notch.
- **Buttons:** Allow is a filled chalk capsule with black text; Deny is an outlined capsule; "Answer in terminal" is plain text.
- **Words:** sentence case, plain verbs, no all-caps labels.
- Menu bar item: Open settings, Doctor, Quit. No Dock icon.
- First run: lists the files and commands from 4.1, 4.2, 4.9, 4.10, and 4.11 and asks before installing. There is one control per agent, under that agent's Doctor lines: "Install Claude Code plugin", "Install Codex plugin", "Install OpenCode plugin" (writes the one plugin file), and "Copy Cursor hooks" (puts the hook lines on the clipboard and writes nothing). Nothing is installed for an agent until its button is clicked. The window opens by itself at launch only while no agent has its integration in place.
- Doctor: per agent, whether the CLI was found (for Cursor: whether `~/.cursor` exists), whether the integration is in place (plugin installed; OpenCode plugin file present and equal to what this version writes; Skerry's lines present in `~/.cursor/hooks.json`), hook binary present and current, time of last event.
- Look: see 4.8. No theme setting.

### 4.9 Codex

Everything in this section comes from OpenAI's Codex documentation, read 2026-12-30 (section 8). None of it was run against a real Codex: the build sandbox has no `codex` CLI and may not touch `~/.codex`.

**What Codex offers.** Codex has lifecycle hooks: a command that receives one JSON object on stdin when an event happens. The documented events are `SessionStart`, `SessionEnd`, `SubagentStart`, `SubagentStop`, `UserPromptSubmit`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PreCompact`, `PostCompact`, `Stop`, `Interrupt`, `PreModelRequest`, and `PostModelRequest`. Every payload carries `session_id`, `transcript_path`, `cwd`, `hook_event_name`, and `model`; subagent hooks use the parent's `session_id`. A `PermissionRequest` hook may allow the request, deny it, or decline to decide, so the approval card is possible. Codex also has a `notify` setting (one event, `agent-turn-complete`); Skerry does not use it, because it is an entry in the user's `config.toml` and the hooks already report the end of a turn.

**How the hooks are installed (hard rule 3).** Codex reads hooks from `~/.codex/hooks.json`, from `[hooks]` in `config.toml`, from a trusted project's `.codex/` folder, and from an enabled plugin (`hooks/hooks.json` in the plugin root). Skerry uses the plugin and nothing else, so it never edits a hook section. Install and removal run the documented CLI and nothing else:

```
codex plugin marketplace add "<support dir>/codex-marketplace"
codex plugin add skerry@skerry
codex plugin remove skerry@skerry
codex plugin marketplace remove skerry
```

"Remove everything" runs the last two for Codex as well as the Claude Code commands in 4.2. Doctor runs `codex plugin list --json` and looks in its `installed` array for an entry with `name` and `marketplaceName` both `skerry` that is not `"enabled": false`.

**The user must trust the hooks, in Codex.** Codex does not run a plugin's hooks until the user has reviewed and trusted them: "Installing or enabling a plugin doesn't automatically trust its hooks." The review is the `/hooks` command inside Codex. Skerry cannot do this step and does not try to: it never passes `--dangerously-bypass-hook-trust` and never writes Codex's trust records. The settings window tells the user to open `/hooks` after installing. Doctor cannot see whether the hooks are trusted; the time of the last Codex event is the only evidence that they run. Codex asks for a new review when a bundled script changes.

**Updates.** Codex runs its own copy of the plugin (`~/.codex/plugins/cache/skerry/skerry/local/`), not Skerry's folder, so refreshing the hook binary in Skerry's folder at launch does not reach Codex. The documentation names no CLI command that refreshes a local plugin's copy. Removing and installing again ("Remove everything", then Install) is the only route this document can name, and Codex will then ask for the review again. Doctor's "Hook binary present and current" line therefore describes Skerry's copy, and says so for Codex. The hook binary rarely changes (4.3), which keeps this rare.

**Hook registration.** `hooks/hooks.json` registers one command, `"${PLUGIN_ROOT}/bin/skerry-hook" codex`:

| Event | Mode | Purpose |
|---|---|---|
| `SessionStart` | async | Create or resume the session. Also fires after compaction (`source` is `compact`), which the reducer already handles. |
| `UserPromptSubmit` | async | State `running`; carries `prompt`. |
| `PermissionRequest` | blocking, `statusMessage` "Waiting for your answer in Skerry", no `timeout` (Codex's default of 600 s applies) | Approval card. |
| `Stop` | async | Turn ended; carries `last_assistant_message`. |
| `Interrupt` | async | Turn interrupted; state `idle`. Codex gives this hook 1 s. |
| `SubagentStart`, `SubagentStop` | async | Subagent count on the parent session. |
| `SessionEnd` | blocking | Remove the session. Codex always runs this hook synchronously and gives it 1 s; the hook needs at most 0.6 s (4.4). |

`async` is Codex's documented background mode: Codex does not wait for the hook. `PreToolUse` and `PostToolUse` are not registered, for the same reason as in 4.2. `PreCompact`, `PostCompact`, `PreModelRequest`, and `PostModelRequest` are not registered: they change nothing the island shows.

**Payload mapping** (`CodexPayload`):

- `session_id` and `cwd` as for Claude Code. Codex sends no session title, so the title is the folder name.
- An event with `agent_id` belongs to a subagent (4.6).
- `PermissionRequest`: `tool_name` `Bash` is "Run command" with `tool_input.command`; `apply_patch` is "Edit files" with the patch text from `tool_input.command`, shown as Codex sent it (first 4000 characters), because the patch format is not part of the hook documentation and is not parsed; any other tool shows its name and its input as formatted JSON. `tool_input.description`, when present, is the reason line.
- The hook's reply uses the same output as Claude Code (4.3); Codex documents the identical shape. Skerry never returns `updatedInput`, `updatedPermissions`, or `interrupt`, which Codex says fail closed.

**Codex waits for the hook before it asks.** The documentation says Codex waits for a command hook to finish, that `PermissionRequest` runs when Codex "is about to ask for approval", and that the normal prompt follows only "if no matching hook decides". So, unlike Claude Code, Codex's own prompt is not on screen while a card is pending, and a card nobody answers holds the agent. To keep hard rule 2:

- While the hook waits, Codex shows the status message "Waiting for your answer in Skerry" in its own interface.
- Skerry hands the request straight back (passthrough, so Codex asks in the terminal) when the card would not be seen or is not needed: when the island is not visible on screen at that moment (for example hidden in a full-screen Space), and when the user is looking at the session's terminal (the check in 4.7; with that setting off, the card always shows).
- "Answer in terminal" hands the request back, as for Claude Code.
- No `timeout` is set, so Codex ends the hook after its default 600 s. The connection closes and the card goes. The documentation does not say what Codex does then; the design assumes its own prompt follows.
- After a hand-back the row shows "running", although Codex is waiting at its own prompt. The same is true for Claude Code after "Answer in terminal".

**Limits that come from Codex's events.** They are not filled in by polling.

- No "failed" state: Codex has no event for a turn that ends in an error. Such a turn shows as finished if `Stop` fires, and stays "running" if it does not.
- No "needs input" state: Codex has no notification event.
- A card appears only when Codex itself would ask: `PermissionRequest` "doesn't run for commands that don't need approval".
- `SessionEnd` fires when Codex closes normally, when an open conversation is archived or deleted, or 30 minutes after a conversation went idle with no client attached. A session also leaves the list when its process exits (4.6), or by dismissal and auto-archive (4.7).
- Hooks do not run for tasks that Codex runs in the cloud.

### 4.10 Cursor

Everything in this section comes from the vendor's documentation, read 2026-12-30 (section 8). None of it was run: the build sandbox has no Cursor and may not touch `~/.cursor`.

**Where the documentation is.** Every `cursor.com/docs/...` address now redirects to `docs.grok.com/build/...`, and cursor.com says "Cursor is now Grok Build." The pages call the product Grok Build and its desktop surface the Agents Window, and they still use Cursor's names for everything Skerry touches: `~/.cursor/hooks.json`, `CURSOR_PROJECT_DIR`, `cursor_version`. Skerry calls the agent Cursor (`Agent.cursor`), after those names. The pages give neither the name nor the bundle identifier of the macOS app.

**What Cursor offers.** Hooks are commands that receive one JSON object on stdin. The Agents Window reads them from `hooks.json` files: enterprise, team, project (`<project>/.cursor/hooks.json`), and user (`~/.cursor/hooks.json`). The file is `{"version": 1, "hooks": {<event>: [{"command": …}]}}`; a `command` "can be a shell string, an absolute path, or a relative path". The documented events are `sessionStart`, `sessionEnd`, `beforeSubmitPrompt`, `preToolUse`, `postToolUse`, `postToolUseFailure`, `beforeShellExecution`, `afterShellExecution`, `beforeMCPExecution`, `afterMCPExecution`, `beforeReadFile`, `afterFileEdit`, `subagentStart`, `subagentStop`, `stop`, `preCompact`, `afterAgentResponse`, `afterAgentThought`, and `workspaceOpen`. Every payload carries `conversation_id`, `generation_id`, `model`, `hook_event_name`, `cursor_version`, `workspace_roots`, `user_email`, and `transcript_path`. Cursor watches the hooks files and reloads them on save. A "Hooks" tab under Customize and a Hooks output channel show which hooks loaded and ran.

**How the hooks get in (hard rule 3).** A plugin can bundle hooks (`.cursor-plugin/plugin.json`, `hooks/hooks.json`), but the documentation gives no way to load a plugin from a local folder: plugins come from the marketplace, after review by the vendor. A third party's only documented route to user-level hooks is the user's own `~/.cursor/hooks.json`. Skerry does not write into it. "Copy Cursor hooks" puts this on the clipboard (one entry per line there), with the real path of Skerry's hook, and the settings window shows the same text:

```json
{
  "hooks": {
    "beforeSubmitPrompt": [{"command": "\"<support dir>/cursor/bin/skerry-hook\" cursor"}],
    "sessionEnd": [{"command": "\"<support dir>/cursor/bin/skerry-hook\" cursor"}],
    "sessionStart": [{"command": "\"<support dir>/cursor/bin/skerry-hook\" cursor"}],
    "stop": [{"command": "\"<support dir>/cursor/bin/skerry-hook\" cursor"}]
  },
  "version": 1
}
```

A user without a hooks file saves this as `~/.cursor/hooks.json`; a user who has one adds the four entries to their `hooks` object. Doctor reads the file and reports the integration as present when each of the four events has an entry with exactly this command, and names the events that lack one. Removal is the user's too: "Remove everything" cannot take the lines out, so its confirmation says to delete them. Lines left behind point at a file that no longer exists; the documentation says a hook that fails this way lets the action proceed ("Other exit codes - Hook failed, action proceeds").

**Hook registration.**

| Event | What Cursor does with the hook | Purpose |
|---|---|---|
| `sessionStart` | "fire-and-forget; the agent loop does not wait" | Create the session. |
| `beforeSubmitPrompt` | "Called right after user hits send but before backend request. Can prevent submission." | State `running`; carries `prompt`. |
| `stop` | "Called when the agent loop ends." | Turn ended; `status` is `completed`, `aborted`, or `error`. |
| `sessionEnd` | "fire-and-forget"; "The response is logged but not used." | Remove the session. |

No `timeout` is set (the default is "platform default", no number given); the hook needs at most 0.6 s (4.4). Not registered: `preToolUse`, `postToolUse`, the shell, MCP, and file hooks (a process per tool call, and see "No approval card"); `afterAgentResponse` (a process per reply, for the row's second line only); `subagentStart` and `subagentStop` (below).

**What the hook prints.** The page says exit code 0 means "Hook succeeded, use the JSON output" and lists "no output" among hook failures, so for Cursor the hook always prints JSON: `{"continue":true}` for `beforeSubmitPrompt` (the documented output field that lets the prompt through) and `{}` for the other three, whose output fields are optional, unused, or not enforced. The line depends only on the event name, never on whether Skerry is running. If the hook cannot read its input it prints nothing, which the page counts as a failed hook that lets the action proceed (`failClosed` is off by default and Skerry's lines do not set it).

**Payload mapping** (`CursorPayload`):

- The session is `conversation_id`; the page says `session_id` is "same as `conversation_id`", and `session_id` is used when `conversation_id` is missing.
- The folder is the first entry of `workspace_roots`. Cursor sends no session title, so the title is the folder name.
- `stop`: `completed` is "finished", `error` is "failed", `aborted` puts the session back to idle. Any other status counts as finished.

**No approval card.** Cursor documents no event for its own permission prompt: there is nothing like `PermissionRequest`, and the page on Claude Code compatibility lists `PermissionRequest` and `Notification` as not supported. What it has is `beforeShellExecution` and `beforeMCPExecution` ("Called before any shell command or MCP tool is executed. Return a permission decision"). They run for every command, not for the ones Cursor would ask about, and the page does not say that `allow` skips Cursor's prompt or that the hook can tell whether Cursor would have asked. A card built on them would put a question in front of every command, including those the user has already allowed in Cursor, and would hold the agent each time, which breaks hard rule 2. So Skerry ships no card for Cursor. While Cursor waits at its own prompt, the row shows "running". What would lift this: a documented event that fires when Cursor is about to ask, with an output that answers it.

**Limits that come from Cursor's events.**

- No "needs approval" and no "needs input" state (above; there is no notification event either).
- No subagent count: `subagentStart` carries `parent_conversation_id`, but `subagentStop` does not, so the count could not be brought down again.
- The row's second line is the prompt while running and the folder afterwards: `stop` carries no last message.
- Sessions leave the list on `sessionEnd` (documented reasons: `completed`, `aborted`, `error`, `window_close`, `user_close`), by dismissal, or by auto-archive. There is no process to watch, so a session whose `sessionEnd` never arrives stays until it is dismissed, archived, or Skerry restarts.
- User hooks do not run for cloud agents ("User-level hooks (`~/.cursor/hooks.json`) are not available in cloud agents").

**Jump-back.** The hook is started by the desktop app, not in a terminal, so it has no controlling terminal and the environment's terminal variables say nothing about the session. The hook sends only `__CFBundleIdentifier`, and a click on the row brings that app to the front (the app-level jump of 4.7). The documentation gives no way to focus one existing window from outside (no URL scheme, no command-line flag), so the VS Code family rule of 4.7 stands. If the app was started from a terminal command, the inherited identifier may be the terminal's (section 9).

**The Terminal UI (`grok`) is deferred.** The same documentation describes a second surface, a terminal program run as `grok`, with a different hook interface: files in `~/.grok/hooks/*.json`, PascalCase events (`SessionStart`, `UserPromptSubmit`, `Stop`, `StopFailure`, `Notification`, `SubagentStart`, `SubagentStop`, `SessionEnd`, and others), camelCase fields (`hookEventName`, `sessionId`, `cwd`), and no event before a permission prompt. A file of Skerry's own in `~/.grok/hooks/` would fit hard rule 3. It is not built in this milestone: the pages do not say that this program is Cursor's command-line agent, and they document the input fields of only two of its events. The page also says the Terminal UI reads `.cursor/hooks.json` "as well"; whether it then runs Skerry's lines, and with which payload, is unknown (section 9).

### 4.11 OpenCode

Everything in this section comes from OpenCode's documentation and its published API description, read 2026-12-30 (section 8). None of it was run against a real OpenCode: the build sandbox has no `opencode` and may not touch `~/.config/opencode`. The plugin file was run once against a stand-in for the plugin API (section 7).

**What OpenCode offers.** The documentation describes OpenCode V2. OpenCode has no hooks file; it has plugins: JavaScript or TypeScript modules that run inside OpenCode's server. A plugin is `export default Plugin.define({ id, async setup(ctx) { … } })`, with `Plugin` imported from `@opencode/plugin`. Inside `setup`:

- `ctx.event.subscribe({ types, signal })` returns an async stream of the server's public events. Each event has `id`, `created`, `type`, `data`, and optionally `location`.
- `ctx.permission.hook("evaluate", callback)` registers a callback that runs "after configured rules are evaluated and before an action runs or a permission prompt is published". It receives `sessionID`, `agent`, `action`, `resources`, `metadata`, `source`, `effect` (`allow`, `ask`, or `deny`), and `message`, and "may change `effect` to `allow`, `ask`, or `deny`". "Hooks run for `allow` and `ask` decisions"; a configured `deny` is final. This is the documented way for another program to answer a permission request, so the approval card is possible.
- The V1 plugin form (`export const X = async ({ client, $ }) => …`) "do[es] not run in V2". Skerry's plugin is V2 only, and OpenCode V1 is not supported.

**How the plugin is installed (hard rule 3).** "OpenCode also loads direct `.ts` and `.js` files … from every discovered `.opencode/plugins/` directory", and "Global plugins use the same discovery layout under the OpenCode config directory", `~/.config/opencode/plugins/`. No entry in `opencode.json` is needed, and "changes under watched config directories reload automatically". Skerry's integration is therefore one file of its own, `~/.config/opencode/plugins/skerry.js` (4.1). "Install OpenCode plugin" writes it; "Remove everything" deletes it; nothing else writes or changes it. Doctor reports the plugin as installed when the file exists and equals what this version of Skerry writes, so after an update that changes the plugin the Install button is available again. The `opencode plugin add` command is for packages and folders named in the configuration file, so Skerry does not run it.

**The plugin file** (`OpenCodePlugin.source`). About sixty lines, no dependency beyond `@opencode/plugin` (which OpenCode provides) and Node's `node:child_process`. The migration page tells authors who used V1's shell helper to "import and manage the process API your plugin uses". It does three things:

1. It starts one loop over `ctx.event.subscribe` for the event types in the table below and, for each event, runs `skerry-hook opencode` with the event as JSON on stdin. It does not wait for the hook.
2. It registers the `evaluate` callback. When `effect` is `ask`, it runs `skerry-hook opencode` with `{"type":"permission.evaluate","data":{sessionID, agent, action, resources, metadata, message}}` on stdin and waits for its output. `{"effect":"allow"}` sets `effect` to `allow`; `{"effect":"deny","message":…}` sets `effect` to `deny` and `message` to the reason; anything else leaves `ask`, so OpenCode asks as usual. When `effect` is `allow`, it returns at once without starting a process.
3. `setup` returns a cleanup function that ends the loop and removes the callback.

Hard rule 2, in the plugin itself: the hook is started with an argument list and no shell; every step is inside `try`/`catch`; a hook that is missing, fails, or prints something unexpected counts as "no answer"; a hook started for an event is ended after 5 s and one waiting for an answer after 600 s; the callback never throws and never changes `effect` except on a well-formed answer. The path of the hook is written into the file as a JSON string.

**Events.**

| Event `type` | `data` | Purpose |
|---|---|---|
| `session.execution.started` | `sessionID` | State `running`. |
| `session.execution.succeeded` | `sessionID` | Turn finished. |
| `session.execution.failed` | `sessionID`, `error` | Turn failed. |
| `session.execution.interrupted` | `sessionID`, `reason` (`user`, `shutdown`, `superseded`, `inactivity`) | Back to idle. |
| `session.deleted`, `session.archived` | `sessionID` | Remove the session. |
| `permission.evaluate` (Skerry's own name, sent by the plugin's callback) | the callback's fields | Approval card. |

Not subscribed: `session.created` (a session shows at its first turn, so sessions that were only opened do not pile up as idle rows that nothing would remove), `session.idle` (carries only the id; the three ending events say how the turn ended), `session.renamed` (below), `permission.asked` and `permission.replied` (the card comes from the callback), and the streaming events (one per token or tool step).

**Payload mapping** (`OpenCodePayload`):

- The session is `data.sessionID`. The folder is `location.directory` when the event has one. OpenCode's title is not used, so the title is the folder name.
- `permission.evaluate`: `action` `shell` is "Run command", `edit` is "Edit file", `read` is "Read file", `webfetch` is "Fetch page"; any other action shows its name. The card's text is the `resources` list, one per line (for `shell` the command), or `metadata` as formatted JSON when the list is empty. `message`, when present, is the reason line.

**OpenCode waits for the callback before it asks.** The callback runs "before … a permission prompt is published", so, as with Codex (4.9), OpenCode's own prompt is not on screen while a card is pending, and a card nobody answers holds the agent. The same rules apply: Skerry hands the request straight back when the island is not visible on screen; "Answer in terminal" hands it back; and the plugin stops waiting after 600 s (the documentation gives no timeout for the callback, so the plugin sets Codex's). The "looking at the session's terminal" hand-back never applies, because an OpenCode session has no known tab. OpenCode has no documented status message to show while it waits.

**Limits that come from OpenCode's interface.**

- No "needs input" state and no subagent count. A subagent runs as a child session with its own id; `session.created` carries its `parentID`, the execution events do not. Such a session may show as a row of its own (section 9).
- No title and no second line beyond the folder: the events carry neither the prompt nor the reply.
- No tab jump and no "stay closed while you are looking": "By default, OpenCode discovers or starts one shared background server for your user account", and the plugin runs there, not in the session's terminal. The hook sends only the server's `__CFBundleIdentifier`. A click brings that app to the front; it is the app that started the server, which is not always the app showing the session. With no identifier the row says "terminal unknown".
- Sessions leave the list when they are deleted or archived in OpenCode, when OpenCode's server exits (the `pid` of 4.3), by dismissal, or by auto-archive. Closing the terminal program alone is not an event.
- A card appears only when OpenCode's rules resolve to `ask`. The default rule set allows almost everything, so many users will see few cards.

### 4.12 Distribution

The commands and file formats in this section come from Apple's, Homebrew's, and GitHub's documentation and from the manual pages of the tools on the build machine, read 2026-12-30 (section 8). What was run is stated at the end of each part; section 9 lists the rest. There is no Apple Developer identity, no notarization credential, no tap repository, and no published release yet, so every step that needs one of them is written and documented but has never run.

**Version.** The version is written in one place: `AppVersion.current` in `Sources/SkerryCore/Update.swift`. It is three whole numbers separated by periods, the format Apple requires for `CFBundleShortVersionString`. `Skerry --version` prints it and exits without starting the app. Everything else takes it from there: the plugin manifests (4.1), and, through the release script, which asks the built `Skerry` binary, the two version keys of `Info.plist`, the archive's name, and the `version` line of the cask. A release's git tag is `v` followed by the version.

**The app bundle.**

```
Skerry.app/Contents/Info.plist
Skerry.app/Contents/MacOS/Skerry
Skerry.app/Contents/MacOS/skerry-hook
Skerry.app/Contents/_CodeSignature/CodeResources      (added by codesign)
```

Apple's table of bundle locations puts both the main executable and a helper tool in `Contents/MacOS`. The app looks for `skerry-hook` in the folder of its own executable, which is that folder in a bundle and the build folder under `swift run Skerry`, so both keep working with the same code. The bundle has no resources, no frameworks, and no icon (Finder shows the generic app icon; the app has no Dock icon in any case).

`scripts/Info.plist` holds every key except the two version keys, which the script adds:

| Key | Value | Why |
|---|---|---|
| `CFBundleIdentifier` | `io.github.ok2ju.skerry` | Reverse-DNS form of the public repository's address. Letters, digits, hyphens, and periods only. It names the user defaults domain and is what macOS records permissions against, so it should not change after the first release. |
| `CFBundleExecutable`, `CFBundleName`, `CFBundlePackageType`, `CFBundleInfoDictionaryVersion` | `Skerry`, `Skerry`, `APPL`, `6.0` | The standard keys of an app bundle. |
| `CFBundleShortVersionString`, `CFBundleVersion` | the version | Added by the script from `Skerry --version`. Both hold the same three numbers. |
| `LSMinimumSystemVersion` | `14.0` | The package's platform (`.macOS(.v14)`). |
| `LSUIElement` | true | "An agent app that runs in the background and doesn't appear in the Dock." The app already sets the accessory activation policy in code; the key says the same before any code runs. |
| `NSAppleEventsUsageDescription` | "Skerry asks your terminal to show the tab of the session you click, and to say which tab is in front, so that it can stay closed for a session you are already looking at." | "This key is required if your app uses APIs that send Apple events." The tab jump and the front-tab check (4.7) run `osascript`, which sends Apple events to the terminal on Skerry's behalf. The text is what macOS shows in its permission question. |

**The release script.** `scripts/release.sh` is one bash file whose steps can be run one at a time:

| Step | What it does |
|---|---|
| `build` | Builds release binaries for `arm64` and `x86_64` (`swift build -c release --triple <arch>-apple-macosx`, once per architecture) and joins each pair with `lipo` into `dist/bin`. It stops if a build's output is not of the architecture asked for. |
| `bundle [<folder>]` | Assembles `dist/Skerry.app` from the `Skerry` and `skerry-hook` binaries in the folder (default `dist/bin`), copies `scripts/Info.plist`, adds the version keys, and checks the result with `plutil -lint`. Taking a folder is what lets this step run where `swift build` cannot. |
| `sign <identity>` | Signs the hook, then the bundle (below), then verifies with `codesign --verify --strict`. |
| `notarize <keychain profile>` | Sends the bundle to Apple's notary service, waits, staples the ticket to the bundle, and checks it (below). |
| `package` | Makes `dist/Skerry-<version>.zip` and prints its SHA-256. If the bundle carries a stapled ticket, it also writes the version and the checksum into `Casks/skerry.rb`. If it does not, it leaves the cask alone and says that the archive is not for release. |
| `all <identity> <keychain profile>` | The five steps in order. Any failure stops the run. |

`dist/` is not committed. The script takes the signing identity's name and the keychain profile's name as arguments. Neither is a secret: the private key and the notary password stay in the keychain, and only `codesign` and `notarytool` use them. The script never reads, stores, or prints a secret and never queries the keychain itself.

The release is a universal binary so that the cask needs no architecture restriction: macOS 14 runs on Intel Macs, and Skerry works without a notch. The two architectures are built one after the other because that needs only the Command Line Tools.

**Signing.** Apple: "Sign code from the inside out" and "Don't pass the `--deep` option to `codesign` when you sign code." So there are two commands, the hook first:

```
codesign --force --sign <identity> --timestamp --options runtime -i io.github.ok2ju.skerry.hook Skerry.app/Contents/MacOS/skerry-hook
codesign --force --sign <identity> --timestamp --options runtime --entitlements scripts/Skerry.entitlements Skerry.app
```

- The identity is a "Developer ID Application" identity, the kind Apple names for distribution outside the Mac App Store.
- `--options runtime` turns on the hardened runtime and `--timestamp` asks for a secure timestamp; the notary service requires both for every executable.
- `-i` gives the hook, which is not bundled code, the identifier "the code would have if it had a bundle ID".
- The hook gets no entitlements. The copies of the hook that Skerry places in its own folder and in the agents' plugins (4.1) are byte-for-byte copies, so they carry the same signature.
- With the identity `-` the script makes an ad-hoc signature without a timestamp. That is for checking the bundle on the build machine; Apple's notary service does not accept it.

**Entitlements.** The app is not sandboxed, so only the hardened runtime's own list applies. `scripts/Skerry.entitlements` requests one:

| Entitlement | Requested | Reason |
|---|---|---|
| `com.apple.security.automation.apple-events` | yes | "Whether the app may prompt the user for permission to send Apple events to other apps." The tab jump and the front-tab check send Apple events to Ghostty, iTerm2, and Terminal.app through `osascript` (4.7). Apple's page describes an app that sends the events itself; it does not say whether events sent by a child `osascript` count as the app's. The entitlement is requested because without it, if they do count, the tab jump would fail silently in the signed app only. It grants nothing by itself: macOS still asks the user once per terminal (section 9). |
| `com.apple.security.cs.allow-jit`, `allow-unsigned-executable-memory`, `disable-executable-page-protection` | no | Skerry creates no executable memory. |
| `com.apple.security.cs.allow-dyld-environment-variables`, `disable-library-validation` | no | Skerry loads no library of its own or of a third party; it links only system frameworks and the Swift runtime. |
| `com.apple.security.cs.debugger`, `com.apple.security.get-task-allow` | no | Skerry attaches to no process. The notary service rejects `get-task-allow`. |
| Camera, microphone, location, contacts, calendars, photos | no | Not used. |

Starting `osascript`, `tmux`, and the agents' command-line tools as child processes, opening the Unix socket, and the one HTTPS request of the update check need no entitlement: Apple's hardened runtime page lists none for child processes, sockets, or network connections. Those belong to the App Sandbox, which Skerry does not use.

**Notarization.** Apple's notary service takes disk images, installer packages, and ZIP archives, not an app bundle, and a ticket cannot be stapled to a ZIP: "run stapler against each item that you added to the archive. Then create a new ZIP file containing the stapled items for distribution." So the steps are:

```
ditto -c -k --keepParent Skerry.app Skerry-notarize.zip
xcrun notarytool submit Skerry-notarize.zip --keychain-profile <profile> --wait
xcrun stapler staple Skerry.app
xcrun stapler validate Skerry.app
spctl --assess --type execute --verbose=2 Skerry.app
ditto -c -k --keepParent Skerry.app Skerry-<version>.zip      (the `package` step)
```

The keychain profile is created once by the owner with `xcrun notarytool store-credentials <profile>`, which asks for the app-specific password at a secure prompt and stores it in the keychain. `stapler staple` is the gate: it fails when the service did not accept the submission, and the script stops there. The hook inside the bundle is covered by the same submission; a ticket cannot be stapled to a lone executable, so the copies of the hook outside the bundle rely on Gatekeeper finding the ticket online, should it ever check them (section 9).

**Archive format: ZIP.** A ZIP needs one `ditto` command, the notary service accepts it, and a cask's `app` stanza takes an app from it. A disk image could be stapled directly but needs `hdiutil`, its own signature, and a layout, for no gain to a Homebrew install.

**Tools.** On the build machine (Command Line Tools 27.2, no Xcode) `codesign`, `ditto`, `lipo`, `plutil`, `spctl`, and `stapler` are in `/usr/bin`, and `xcrun --find notarytool` answers with a path inside the Command Line Tools. Apple's page says only "Xcode 13 or later supports this tool." Xcode is therefore not needed on this machine; a machine with older Command Line Tools may differ.

**Run in the build sandbox (2026-12-30), and not run.** Run: `bundle` against the binaries the sandbox's `swiftc` script builds, and against a universal pair made from a second `swiftc` build for `x86_64` and `lipo`; `sign -`; `package`. With stand-ins for `xcrun` and `spctl` that do nothing and succeed, `notarize` and the cask-writing branch of `package` were run to check the script's own flow. Section 7 gives the results. Not run: `build` (`swift build` does not work in the sandbox), signing with a Developer ID, the real `notarytool` and `stapler staple`, and `spctl`, which fails in the sandbox with "internal error in Code Signing subsystem".

**Homebrew cask.** `Casks/skerry.rb` is kept in this repository and copied by the owner into their tap repository, where Homebrew expects it at `Casks/skerry.rb`. A tap that is added with the one-argument form `brew tap <user>/<name>` must be a repository named `homebrew-<name>`; the guide uses `ok2ju/homebrew-tap`, which users install from with `brew tap ok2ju/tap` and `brew install ok2ju/tap/skerry`. Homebrew says "Non-official taps require explicit trust by default" and "Install a fully qualified item to trust only that item", which is why the guide gives the fully qualified name.

| Stanza | Value | Note |
|---|---|---|
| `version`, `sha256` | written by `scripts/release.sh package` | Until the first release there is no archive, so `sha256` holds the marker `not-released-yet`, not a checksum. The cask cannot be installed in that state. |
| `url` | `https://github.com/ok2ju/skerry/releases/download/v#{version}/Skerry-#{version}.zip` | The asset of the GitHub release with the tag `v<version>`. |
| `name`, `desc`, `homepage` | "Skerry", "Notch display for local AI coding agent sessions", the repository | |
| `depends_on macos:` | `:sonoma` | "Declares the minimum compatible macOS release": macOS 14. |
| `app` | `Skerry.app` | Homebrew moves it to `/Applications` and removes it on uninstall. |
| `uninstall quit:` | `io.github.ok2ju.skerry` | Asks a running Skerry to quit first. Its hooks then exit silently (hard rule 2). |
| `zap trash:` | `~/Library/Application Support/Skerry`, `~/.config/opencode/plugins/skerry.js`, `~/Library/Preferences/io.github.ok2ju.skerry.plist` | Only with `brew uninstall --zap`: everything Skerry itself writes (4.1) and its settings. |
| `caveats` | text | Says what Homebrew cannot undo (below). |

What an uninstall leaves, stated in the cask's caveats: `brew uninstall` removes the app only. `--zap` also removes Skerry's folder, the OpenCode plugin file, and the settings. Neither can remove what the agents' own tools recorded when a plugin was installed (4.1: entries in Claude Code's settings and `~/.claude/plugins`, in `~/.codex/config.toml` and `~/.codex/plugins`), nor the lines the user added to `~/.cursor/hooks.json`. Those are removed by "Remove everything" in Skerry's settings window (the plugins) and by the user (the Cursor lines), so the caveats ask the user to click "Remove everything" before uninstalling. If they do not, the leftover hooks point at a program that is gone or cannot reach Skerry, and the agents carry on (hard rule 2).

No `livecheck` stanza and no `auto_updates`: the owner updates the cask with the release script, and the app does not update itself. Nothing in this part was run except `ruby -c Casks/skerry.rb`: no `brew` command of any kind.

**Updates.** Updating is left to Homebrew (`brew upgrade skerry`). The app adds one thing: a "Check for updates" button in the settings window, next to the version.

- A click sends one request: `GET https://api.github.com/repos/ok2ju/skerry/releases/latest`, GitHub's documented "Get the latest release", which answers with "the most recent non-prerelease, non-draft release". The request carries the headers GitHub asks for (`Accept: application/vnd.github+json`, `X-GitHub-Api-Version: 2022-11-28`, and a `User-Agent` of `Skerry/<version>`), no credentials, and nothing about the user or their sessions. It has a 10 s timeout and uses a session that keeps no cookies and no cache on disk.
- The answer's `tag_name`, without a leading `v`, is read as a version and compared with `AppVersion.current`. The line next to the button then says "Skerry <version> is up to date", or "Skerry <version> is available. Update it the way you installed it: with Homebrew, or from the release page", with a link that opens `https://github.com/ok2ju/skerry/releases/latest` in the browser. The link's address is fixed in the app, not taken from the answer.
- Anything else is a failed check: no connection, a timeout, a status other than 200 (404 while no release exists; 403 or 429 when GitHub's limit of 60 unauthenticated requests per hour for the address is used up), an answer over 1 MB, an answer that is not the documented JSON, or a tag that is not a version. The line says "Could not check for updates." Nothing else happens: no alert, no entry in the Doctor log, no retry.
- Skerry makes no network request other than this one, and this one only on the click. There is no check at launch, no schedule, and no setting that would add one (hard rule 1). Nothing is downloaded and nothing is installed by the app.
- Version comparison (`AppVersion`) is by number, part by part, with missing parts counted as zero, so `0.10.0` is newer than `0.9.0` and `1.0` equals `1.0.0`. Text that is not one to three whole numbers separated by periods is not a version.

Rejected: the Sparkle framework. Its documentation says it must be embedded in the app bundle, needs its own EdDSA signing key, a hosted appcast file, and `CFBundleVersion` discipline, and by default checks "in the background once every 24 hours" after asking the user. That is the package's first third-party dependency, a second signing key to guard, and a repeating check, to replace a `brew upgrade`.

The update check has never run against a real release: there is none, and the app cannot be launched in the build sandbox.

## 5. Edge cases

| Case | Behaviour |
|---|---|
| Skerry not running | Hook exits 0 in under 300 ms. Native prompt as usual. |
| Skerry quits with a card pending | Connection closes; hook exits 0 empty. |
| Hook cancelled or timed out by Claude Code | Connection closes; card removed. |
| Agent crashes without `SessionEnd` | Process source fires; session removed; its cards removed. |
| `/clear` or resume | `SessionEnd` then `SessionStart`; a repeated `session_id` reuses the session. |
| Permission mode where no request fires | No card; other states still tracked. |
| Path or title with non-ASCII text | UTF-8 end to end; no escaping in the UI. |
| Display connected or removed | Panel repositioned from current screen list. |
| Second Skerry instance | Quits at start. |
| Stale socket after a crash | Removed at start. |
| Sleep and wake | Broken pipes are ignored on both sides. |
| `claude` not in a known location | Doctor reports it and lists where it looked (`~/.local/bin`, `~/.claude/local`, `/opt/homebrew/bin`, `/usr/local/bin`). Install is disabled. The login shell is not sourced. |
| Envelope the app cannot decode | The app answers passthrough at once, so no hook waits on a card that cannot be shown. |
| Non-default `CLAUDE_CONFIG_DIR` | Not supported in M1 (the plugin commands' handling of it is undocumented). Doctor says so. |
| Terminal app quit while its tmux session lives on | No tab script runs (it would launch the app). The tmux pane is still selected. |
| Tab with the session's tty not found | The script fails; Doctor log; the app is already in front. |
| Dismissed or archived session gets a new event | The row comes back, built from that event. |
| Finished session starts a new turn before 30 minutes pass | The pending archive action finds a different finish time and does nothing. |
| Request arrives while the user looks at its terminal | Island stays collapsed with the amber light and count. Shortcuts do not act, because the island is not open. |
| Request arrives while a full-screen app is in front | Panel is not in that Space. Shortcuts do not act, because the panel is not visible. |
| Two cards, the target is resolved | The next card becomes the target and cannot be answered by shortcut for 1 s. |
| Another app uses the same key combination | It keeps working whenever no card can be answered by shortcut. |
| `codex` not in a known location | Doctor reports it and lists where it looked (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`). The Codex Install button is disabled. |
| Codex plugin installed, hooks not yet trusted in `/hooks` | Codex sends nothing. Doctor shows the plugin as installed and "no event since launch" for Codex; the settings window names the `/hooks` step. |
| Hooks turned off in Codex (`[features] hooks = false`) | Same as above: no events. Skerry does not read Codex's configuration to find out. |
| Codex request while the island is hidden, or while the user looks at that terminal | Handed back at once; Codex asks in the terminal. No card. |
| Codex card pending, the user moves to a full-screen Space | The card is not visible there. Codex waits until the user comes back and answers, or until its 600 s hook timeout. |
| Codex card not answered for 600 s | Codex ends the hook; the card is removed. |
| Same `session_id` from Claude Code and from Codex | Two sessions: the key includes the agent. |
| Non-default `CODEX_HOME` | Not supported. Skerry runs `codex` with the app's environment, which does not include variables set in a shell profile, so the plugin could be installed into a different Codex home from the one the user's sessions use. |
| `skerry-hook` called with an unknown agent name | Forwards nothing, exits 0. |
| Skerry not running, Cursor hook fires | The hook still prints its fixed line (`{"continue":true}` or `{}`) and exits 0, in under 300 ms. |
| `~/.cursor/hooks.json` missing, unreadable, or not JSON | Doctor shows Cursor's hooks as not present. Skerry does not create or repair the file. |
| Only some of the four Cursor entries present | Doctor shows "not present" and names the missing events. The events that are registered still arrive. |
| Skerry removed while its lines are still in `~/.cursor/hooks.json` | The command fails to start; per the documentation the action proceeds. The Hooks output channel in Cursor shows the failure until the user deletes the lines. |
| Cursor started from a terminal command | The inherited bundle identifier may be the terminal's; the jump then goes to that terminal. Unverified (section 9). |
| `~/.config/opencode/plugins/skerry.js` deleted by the user | Doctor shows the plugin as not installed. Skerry does not put it back until Install is clicked. |
| The plugin file differs from what this version writes (older Skerry, or edited) | Doctor shows it as not installed; Install overwrites it. |
| `skerry-hook` missing while the OpenCode plugin is loaded | The process fails to start; the plugin treats that as no answer. OpenCode asks as usual and no event is forwarded. |
| OpenCode request while the island is hidden | Handed back at once; OpenCode asks in the terminal. No card. |
| OpenCode card not answered for 600 s | The plugin ends the hook; the connection closes, the card is removed, and OpenCode asks in the terminal. |
| OpenCode's server exits | Its sessions leave the list (process source on the server's `pid`). |
| Non-default OpenCode configuration folder | Not supported: the documentation names `~/.config/opencode` only, and Skerry writes its plugin there. |
| OpenCode V1 | Not supported. V1 plugins have another form, and what V1 does with a V2 file in this folder is not documented (section 9). |
| "Check for updates" with no connection, a timeout, or GitHub's rate limit reached | The line next to the button says "Could not check for updates." Nothing else changes and nothing is retried. |
| "Check for updates" before any release exists | GitHub answers 404; shown as a failed check. |
| The latest release's tag is not `v` and three numbers (for example `v1.0.0-beta`) | A failed check. GitHub's "latest" already leaves out prereleases and drafts. |
| The running version is newer than the latest release (a build from source) | "Skerry <version> is up to date." |
| "Check for updates" clicked twice | The button is disabled while a check runs; one request at a time. |
| `scripts/release.sh package` on a bundle without a stapled ticket | The archive is made and its checksum printed; `Casks/skerry.rb` is not changed; the script says the archive is not for release. |
| Notarization is refused | `notarytool` reports the status; `stapler staple` then fails and the script stops before `package`. `xcrun notarytool log <id> --keychain-profile <profile>` gives Apple's reasons. |
| `scripts/release.sh bundle` given a folder without both binaries, or a binary whose `--version` is not three numbers | The script stops with a message; `dist/Skerry.app` is not left half made. |
| A build made for one architecture reports another | `build` stops before `lipo`. |
| `brew uninstall` without "Remove everything" first | The app is gone; the agents' plugin records and Skerry's folder remain. The hooks cannot reach Skerry and exit 0. The cask's caveats say how to clean up. |
| Settings made under `swift run Skerry` | Kept in a different defaults domain from the bundled app's; they are not carried over. |

## 6. Security

- The socket is reachable only by the same user. A process of that user can already act as the user, so events are not authenticated.
- A decision travels only on the connection the requesting hook opened. Another process cannot answer someone else's request.
- "Allow" is sent only on a click in the card, or on the allow shortcut once the user has turned shortcuts on (4.7 lists the conditions). There is no auto-approve.
- Values sent to `tmux` and `osascript` (pane id, tty) are validated and passed as arguments. Script text is constant.
- Payload text is displayed, never executed or interpolated into a shell command.
- Codex's hook trust review belongs to the user. Skerry never bypasses it and never records trust for its own hooks (4.9).
- The OpenCode plugin starts `skerry-hook` with an argument list, never through a shell, and the hook's path is written into the plugin as a JSON string literal. The plugin changes a permission decision only on a well-formed answer from the hook; every other outcome leaves OpenCode's own decision in place (4.11).
- `~/.cursor/hooks.json` is read, parsed as JSON, and compared with Skerry's command. Nothing in it is run or shown.
- The update check is the app's only network request and happens only on a click (4.12). It sends no credentials and nothing about the user. The answer is data: only `tag_name` is read, as numbers; no address from the answer is opened, and nothing is downloaded or run.
- The release script holds no secret and reads none. The signing identity and the notary profile are named by the person who runs it; `codesign` and `notarytool` take the private key and the password from the keychain themselves.
- The released app runs under the hardened runtime with one entitlement (Apple events, 4.12). Both executables are signed; the hook has no entitlements.

## 7. Validation

Automated (`swift test`, Swift Testing):

- Reducer: each transition in 4.6, subagent events, unknown-session creation, removal.
- Payload decoding against the captured fixtures from M0.
- Hook: no socket present gives empty output in under 500 ms. Allow, deny, and passthrough produce the exact output in 4.3. App goes away mid-wait gives empty output.
- Server: stalled clients do not delay another client. An oversized line or a non-envelope line closes only that connection. A hook that dies while waiting closes its card.
- Plugin files: generated `plugin.json`, `hooks.json`, `marketplace.json` parse and contain the events in 4.2.
- Jump and watch: tty and pane validation; the tty is the last `osascript` argument and appears in no script line; no script contains a command that creates a window or tab; the tmux answer is parsed into the clients viewing the pane; "looking at" is true only for a front tab that matches.
- Dismiss and auto-archive: which states may be dismissed; a finished session is archived only with the same finish time and no pending request.
- Shortcut target: stays while pending, moves only when resolved, and is not armed for the first second.
- Codex payload decoding: each registered event, subagent events, events Skerry does not register, and a turn through the shared reducer. The fixtures are written from the documented fields (4.9); they are not captured from a real Codex run.
- Codex plugin: the generated `hooks.json` holds the events in 4.9, only `PermissionRequest` and `SessionEnd` block, and no `timeout` is set; the marketplace and plugin files have the documented names and fields (checked without writing them, because the build sandbox refuses atomic writes; the shared write step is covered by the Claude Code plugin test); the answer of `codex plugin list --json` is read as installed only for an enabled `skerry` entry of the `skerry` marketplace.
- Agents: the install and removal commands are exactly those in 4.2 and 4.9; which executable counts as the agent process; an unknown agent name forwards nothing.
- Cursor payload decoding: each registered event, the three `stop` statuses, events Skerry does not register, and a turn through the shared reducer. Cursor hooks: the text to copy parses as a version 1 hooks file with the four events of 4.10 and the quoted hook path; the presence check accepts a file that also holds other hooks and names the missing events otherwise; the hook's fixed output per event; no payload waits for a decision. The fixtures are written from the documented fields; they are not captured from a real Cursor run.
- OpenCode payload decoding: each subscribed event, the permission payload for each named action, events Skerry does not subscribe to, and a turn through the shared reducer. OpenCode plugin: the generated file holds the documented entry points, the event types of 4.11, the hook path as a JSON string, and no shell; only `permission.evaluate` waits for a decision; the hook's answers have the shape the plugin reads. The fixtures are written from the published API description; they are not captured from a real OpenCode run.
- New agents and the terminal: a Cursor or OpenCode hook sends the bundle identifier only, and never a tty or tmux pane.
- Versions and the update check: plain versions and release tags are read, text that is not one to three whole numbers is refused, comparison is by number; the version of the build is three numbers; a newer `tag_name` is "available", the same or an older one is "up to date", and any other status or body is a failed check; the request's address and headers, with no credentials. The answers are written from GitHub's documented fields; none was fetched.

Checked by hand in the build sandbox, once (2026-12-30), not part of `swift test`: the generated `skerry.js` passes `node --check`, and it was loaded under Node 24 with a stand-in for `@opencode/plugin` and a stand-in hook. With a hook that prints `{"effect":"allow"}` the callback set `allow`; with `deny` it set `deny` and the message; with a missing hook, a hook that prints nothing, a hook that prints text that is not JSON, and a hook that prints an unknown `effect` it left `ask` and did not throw; a payload that cannot be written as JSON started no process and left `ask`; a hook that does not answer was ended at the limit (run with the limit shortened to 0.3 s) and left `ask`; an `allow` decision started no process; events from the stand-in stream reached the hook's stdin unchanged; afterwards no process or timer was left. This shows the file's own logic, not that OpenCode loads it.

Distribution, checked by hand in the build sandbox, once (2026-12-30), not part of `swift test`. The binaries came from `swiftc`, not from `swift build`:

- `scripts/release.sh bundle <folder>` built `dist/Skerry.app` from an `arm64` pair and from a universal pair (a second `swiftc` build for `x86_64`, joined with `lipo`). `plutil -lint` accepted the `Info.plist`, which held the ten keys of 4.12 with version `0.1.0`. A folder without the binaries stopped the script before anything was created.
- `scripts/release.sh sign -` signed the hook and the bundle ad hoc. `codesign --verify --strict` reported "valid on disk" and "satisfies its Designated Requirement". `codesign -d` showed the flags `adhoc,runtime`, the identifiers `io.github.ok2ju.skerry` and `io.github.ok2ju.skerry.hook`, the one entitlement on the app, and none on the hook.
- From inside the signed bundle, `Skerry --version` printed `0.1.0`, `Skerry --snapshot` drew its ten pictures, and `skerry-hook` with an unknown agent name exited 0.
- `scripts/release.sh package` made `dist/Skerry-0.1.0.zip`, printed its SHA-256, said "NOT FOR RELEASE", and left `Casks/skerry.rb` unchanged. Unpacked with `ditto -x -k`, the archive gave a bundle that still passed `codesign --verify --strict`, with both files executable.
- With stand-ins for `xcrun` and `spctl` that print their arguments and succeed: `notarize` called `notarytool submit … --keychain-profile <profile> --wait`, `stapler staple`, `stapler validate`, and `spctl --assess` in that order; with a stand-in that fails `stapler staple` the script stopped there with a non-zero exit; `package` then wrote the version and the printed checksum into the cask, and `ruby -c` accepted the file. The cask was put back to its marker afterwards. This shows the script's own flow, not that Apple's tools or service accept anything.
- `plutil -lint` accepted `scripts/Info.plist` and `scripts/Skerry.entitlements`; `ruby -c` accepted `Casks/skerry.rb`; `bash -n` accepted `scripts/release.sh`.
- `spctl --assess` could not be tried: in the sandbox it fails with "internal error in Code Signing subsystem". `xcrun stapler validate` ran and reported, correctly, that the bundle has no ticket.

Connection tests run over a socket pair, so they need no socket file. Three tests do need one, or the system temporary folder, and fail in a sandbox that forbids binding Unix sockets.

Manual, on a real Mac (cannot run in the build sandbox):

- `claude plugin validate` accepts the generated marketplace.
- Notch fit on a notch display and on an external display.
- Approval round trip: allow, deny, answer in terminal, quit Skerry while pending.
- Ten idle sessions for ten minutes: CPU under 1%, memory under 150 MB in Activity Monitor.
- Remove everything, then confirm no Skerry entry remains in Claude settings and the support directory is gone.
- Tab jump in Ghostty, iTerm2, and Terminal.app, each with two windows and several tabs, with and without tmux. No new window or tab may appear.
- With the session's tab in front: a permission request and a finished turn leave the island collapsed. With another tab or app in front: the island opens.
- Enter full screen in any app: the island is gone in that Space and back in the others.
- Dismiss a finished row; wait out the 30 minutes for another.
- Turn shortcuts on: both combinations answer the marked card and nothing else; with the island collapsed or hidden they do nothing; the keys reach other apps when no card is open.
- Codex, none of it done yet: install the plugin from the settings window; trust the hooks with `/hooks`; a session appears, runs, finishes, and leaves; allow, deny, and Answer in terminal each reach Codex; with the session's tab in front, or the island hidden, Codex asks in the terminal at once; with Skerry not running, Codex behaves as if the plugin were not installed; Remove everything leaves no `skerry` entry in `codex plugin list` or `codex plugin marketplace list`.
- Cursor, none of it done yet: copy the hooks from the settings window into `~/.cursor/hooks.json`; the Hooks tab in Cursor lists the four entries without an error; Doctor shows them as present; a session appears, runs, finishes, fails, and leaves; a prompt is not held up with Skerry running or not running; a click on the row brings Cursor to the front and opens no window; after deleting the lines Doctor shows them as not present.
- OpenCode, none of it done yet: Install writes `~/.config/opencode/plugins/skerry.js` and OpenCode loads it without an error in its log; a session appears at its first prompt, finishes, fails, and leaves when deleted; with a rule that resolves to `ask`, allow, deny, and Answer in terminal each reach OpenCode; with the island hidden OpenCode asks at once; with Skerry not running OpenCode behaves as if the plugin were not installed; Remove everything deletes the file and leaves the rest of `~/.config/opencode` as it was.
- Distribution, none of it done yet (`docs/release.md` has the commands): `swift build` and `swift test` outside the sandbox; `scripts/release.sh all` with a Developer ID identity and a notary profile; `stapler validate` and `spctl --assess` accept the bundle; the unpacked app opens without a Gatekeeper warning, has no Dock icon, and looks as it does under `swift run Skerry`; Doctor shows the hook as present and current, and events arrive through the signed hook; the first tab jump brings up the macOS question with the sentence from `Info.plist` and then works; "Check for updates" says up to date, available, and could not check (network off) as the case may be, and the link opens the release page; the release asset's address equals the cask's `url`; `brew audit --cask --online`, `brew install ok2ju/tap/skerry`, `brew upgrade skerry` after a second release, and `brew uninstall --zap skerry`, after which nothing of 4.12's list is left.

## 8. References

Claude Code documentation, read 2026-12-30:

- Hooks: https://code.claude.com/docs/en/hooks and https://code.claude.com/docs/en/hooks-guide
- Plugin manifest: https://code.claude.com/docs/en/plugins/manifest-reference
- Plugin CLI: https://code.claude.com/docs/en/plugins/cli-reference
- Plugin loading: https://code.claude.com/docs/en/plugins/loading
- Marketplaces: https://code.claude.com/docs/en/plugin-marketplaces

Codex documentation (OpenAI), read 2026-12-30. The `developers.openai.com/codex/...` addresses now redirect to `learn.chatgpt.com/docs/...`; each page was read as Markdown by adding `.md` to its address.

- Hooks (events, payload fields, outputs, `async`, `timeout`, `statusMessage`, trust review, plugin-bundled hooks, turning hooks off): https://learn.chatgpt.com/docs/hooks (reached from https://developers.openai.com/codex/hooks)
- Plugin packaging (plugin folder, `.codex-plugin/plugin.json`, marketplace file, `codex plugin marketplace` commands, the plugin cache, `PLUGIN_ROOT`, hook trust): https://developers.openai.com/plugins/build/plugins (reached from https://developers.openai.com/codex/plugins/build)
- Plugins overview: https://learn.chatgpt.com/docs/plugins
- CLI commands (`codex plugin add`, `list`, `remove`, `codex plugin marketplace`, and the fields of their `--json` output): https://learn.chatgpt.com/docs/developer-commands. The page's command tables are not in its Markdown form; the argument form `PLUGIN@MARKETPLACE` was read from the CLI source, https://github.com/openai/codex/blob/main/codex-rs/cli/src/plugin_cmd.rs
- Install methods (standalone installer, npm, Homebrew cask): https://learn.chatgpt.com/docs/codex/cli. The installer script, https://chatgpt.com/codex/install.sh, places the binary in `~/.local/bin`.
- `notify`: https://learn.chatgpt.com/docs/config-file/config-advanced
- Hook input schemas (cross-check of field names; the hooks page says the `main` branch may be ahead of the release): https://github.com/openai/codex/tree/main/codex-rs/hooks/schema/generated
- The repository's `docs/` folder (https://github.com/openai/codex/tree/main/docs) was listed. It has no page on hooks or plugins; `docs/config.md` mentions hooks only for administrators (`allow_managed_hooks_only`).

Cursor documentation, read 2026-12-30. Every `cursor.com/docs/...` address answers with a redirect to `docs.grok.com/build/...`; the pages there call the product Grok Build.

- The rename ("Cursor is now Grok Build."): https://cursor.com/ and https://cursor.com/changelog
- Hooks in the Agents Window (file locations and priority, file format, events, payload and output fields, exit codes, fail-open rules, working directory, environment variables, reload on save, the Hooks tab, cloud agents, comparison with the Terminal UI): https://docs.grok.com/build/agents-window/hooks (reached from https://cursor.com/docs/agent/hooks)
- Claude Code hook compatibility (`PermissionRequest` and `Notification` not supported): https://docs.grok.com/build/agents-window/reference/third-party-hooks
- Plugins (layout, bundled hooks, marketplace only, no local folder): https://docs.grok.com/build/agents-window/reference/plugins (reached from https://cursor.com/docs/plugins/building)
- Hooks in the Terminal UI (`~/.grok/hooks/*.json`, events, timeouts, reads `.cursor/hooks.json`): https://docs.grok.com/build/features/hooks
- Terminal UI overview (`grok` command, installer) and settings reference (`GROK_CURSOR_HOOKS_ENABLED`): https://docs.grok.com/build/overview and https://docs.grok.com/build/settings/reference

OpenCode documentation, read 2026-12-30. The pages describe OpenCode V2.

- Plugins (where they load from, `~/.config/opencode/plugins/`, direct `.js` files, the `plugins` configuration key, `opencode plugin` commands, reload): https://opencode.ai/docs/plugins/
- Building plugins (`Plugin.define`, parts, `@opencode/plugin`): https://opencode.ai/docs/build/plugins/
- Server plugins (`setup`, `ctx.event.subscribe`, `ctx.permission.hook("evaluate")` and its fields, `ctx.location`, hook registration): https://opencode.ai/docs/build/plugins/server/
- Migration from V1 (V1 plugins do not run in V2, the V1 to V2 table, the process API note): https://opencode.ai/docs/build/plugins/migrate-v1/
- Permissions (rules, `allow`, `ask`, `deny`, default rule set, replies): https://opencode.ai/docs/permissions/
- Server API and command line (event type list, the shared background server): https://opencode.ai/docs/server/ and https://opencode.ai/docs/cli/
- Event schemas (`data` fields of the `session.execution.*`, `session.deleted`, `session.archived`, and `permission.*` events): https://opencode.ai/openapi.json. The file is about 1.1 MB and was read in parts; the definition of `Location.Ref` was not in the parts read.
- Install methods: https://opencode.ai/docs/. The install folder `$HOME/.opencode/bin` is from the README of https://github.com/anomalyco/opencode

Terminal scripting, read 2026-12-30:

- iTerm2 scripting: https://iterm2.com/documentation-scripting.html (`tty` of a session, `select` on session, tab, and window, `current window`, `current session`, `windows`, `tabs`, `sessions`). The site's navigation labels AppleScript support "Deprecated".
- Terminal.app scripting dictionary: `/System/Applications/Utilities/Terminal.app/Contents/Resources/Terminal.sdef` (`tty` and `selected` of a tab, `frontmost` of a window, `selected tab` of a window).
- Ghostty scripting dictionary: `Ghostty.sdef` inside Ghostty.app 1.4.0 (`focus`, `tty` of a terminal, `front window`, `selected tab`, `focused terminal`).
- VS Code command line and URLs: https://code.visualstudio.com/docs/configure/command-line
- tmux 3.6a manual page, tmux(1): `display-message -p -t`, `pane_active`, `window_active_clients_list`.

Apple documentation, read 2026-12-30:

- `fullScreenAuxiliary` ("The window displays on the same space as the full screen window."): https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/fullscreenauxiliary
- `canJoinAllSpaces`: https://developer.apple.com/documentation/appkit/nswindow/collectionbehavior-swift.struct/canjoinallspaces
- `NSEvent.addGlobalMonitorForEvents` (key events need Accessibility; events cannot be stopped): https://developer.apple.com/documentation/appkit/nsevent/addglobalmonitorforevents(matching:handler:)
- `NSWindow.occlusionState`: https://developer.apple.com/documentation/appkit/nswindow/occlusionstate-swift.property
- `NSWindow.isOnActiveSpace`: https://developer.apple.com/documentation/appkit/nswindow/isonactivespace
- `NSWorkspace.frontmostApplication`: https://developer.apple.com/documentation/appkit/nsworkspace/frontmostapplication
- `RegisterEventHotKey`: the comment in `CarbonEvents.h` of the macOS SDK (HIToolbox). Its web page could not be read (HTTP 404).

Distribution, read 2026-12-30. Apple's pages are drawn by a script in the browser; each was read as JSON at `https://developer.apple.com/tutorials/data/documentation/<path>.json`.

- Notarization requirements (Developer ID certificate, hardened runtime, secure timestamp, no `get-task-allow`): https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution
- Notarization from the command line (`notarytool store-credentials`, `submit --keychain-profile --wait`, `log`, accepted archive kinds, the `ditto` command, stapling and ZIP archives, "Xcode 13 or later supports this tool"): https://developer.apple.com/documentation/security/customizing-the-notarization-workflow
- Signing for distribution (inside out, no `--deep`, `-o runtime`, `--timestamp`, `--entitlements`, `-i` for nonbundled code, "Developer ID Application", `security find-identity`): https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac. The last fifth of the page (reference links) was not read verbatim.
- Packaging (ZIP with `ditto -c -k --keepParent`, "You can't sign zip archives", disk images and packages staple directly): https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution
- Bundle layout (main executable and helper tool in `Contents/MacOS`): https://developer.apple.com/documentation/bundleresources/placing-content-in-a-bundle
- Hardened runtime and its entitlements: https://developer.apple.com/documentation/security/hardened-runtime
- Apple events entitlement: https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events
- `Info.plist` keys: https://developer.apple.com/documentation/bundleresources/information-property-list/nsappleeventsusagedescription, and the pages of the same folder for `lsuielement`, `lsminimumsystemversion`, `cfbundleidentifier`, `cfbundleshortversionstring`, and `cfbundleversion`
- Tools on the build machine (macOS 27.2, Command Line Tools 27.2): `xcrun notarytool submit --help` and `store-credentials --help` (`--keychain-profile`, `--wait`, the secure password prompt, `--key` for an App Store Connect API key), and the manual pages codesign(1) (`--options runtime`, `--timestamp`, `--strict`), stapler(1) (`staple`, `validate`), and spctl(8) (`--assess --type execute`); `swift build --help` (`--triple`, `--show-bin-path`, `-c release`).
- Homebrew cask format (required stanzas, `version`, `sha256`, `url`, `name`, `desc`, `homepage`, `app`, `depends_on macos:`, `uninstall quit:`, `zap trash:`, `caveats`, tokens, `Casks/` in a tap): https://docs.brew.sh/Cask-Cookbook
- Homebrew taps (the `homebrew-` name, `brew tap`, trust of non-official taps, fully qualified names): https://docs.brew.sh/Taps and https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap
- Homebrew commands (`upgrade`, `uninstall --zap`, `audit --cask --online`): https://docs.brew.sh/Manpage. Homebrew's Gatekeeper rule for its own casks: https://docs.brew.sh/Acceptable-Casks
- GitHub "Get the latest release" (path, the meaning of "latest", `tag_name`, 404): https://docs.github.com/en/rest/releases/releases
- GitHub REST headers and rate limits (`User-Agent` required, `Accept`, `X-GitHub-Api-Version`, 60 unauthenticated requests per hour, 403 or 429): https://docs.github.com/en/rest/using-the-rest-api/getting-started-with-the-rest-api and https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- Links to releases (`/releases/latest`): https://docs.github.com/en/repositories/releasing-projects-on-github/linking-to-releases
- `gh release create` (`--verify-tag`, `--title`, `--notes`): https://cli.github.com/manual/gh_release_create
- Sparkle, read to decide against it (embedded framework, EdDSA key, appcast, daily background check): https://sparkle-project.org/documentation/ and https://sparkle-project.org/documentation/customization/

## 9. Unverified points

Confirmed by the first real run (2026-12-30, Ghostty with tmux):

- The terminal's own permission prompt stays visible while the island card is pending.
- Hook entries without a `matcher` load and fire.
- Hooks inherit `__CFBundleIdentifier` (the jump reached the right app).

Still open. The documentation was silent or could not be read in full on these:

1. Field names of the `Notification`, `Stop`, `SubagentStart`, and `SubagentStop` payloads. The row summary depends on `prompt` and `last_assistant_message`.
2. Whether answering in the terminal while a card is pending cancels the hook, which is what removes the card.
3. What Claude Code does when a `PermissionRequest` hook times out (the design assumes the normal prompt follows).
4. Whether the tab jumps work. All three depend on the hook capturing the right tty (the row's tooltip shows what was captured) and on the Automation permission prompt appearing for an app run from a terminal. Ghostty: whether `whose tty is` is accepted. iTerm2: the script was written from the documentation and could not even be compiled here, because iTerm2 is not installed; the bundle identifier `com.googlecode.iterm2` was not found in the documentation and comes from common knowledge (if it is wrong, iTerm2 gets the app-level jump). Terminal.app: the script compiles against the dictionary but was never run. The tmux pane jump was not exercised in the first test (the session ran in a plain tab).
5. Whether hooks inherit `TERM_PROGRAM`, `TMUX`, `TMUX_PANE`, and `ITERM_SESSION_ID` (documented only as "inherit the parent environment").
6. Whether the hook's parent is the agent process or an intermediate shell, and whether the rule in 4.3 finds the agent process for both native and npm installs.
7. The output format of `claude plugin list --json`. Doctor only checks that it contains `skerry@skerry`.
8. Whether `AskUserQuestion` reaches the app as a `PermissionRequest`, a `Notification`, or neither.
9. Whether opening an already-running terminal app through the workspace ever creates a new window (hard rule 5).
10. Staying closed for a watched session, as a whole: never run. In particular: whether each terminal answers the front-tab question as written; whether tmux client names in `window_active_clients_list` are tty paths and how the list is separated (the manual says only "List of clients viewing this window"; anything else parses as "not looking", so the island opens as before); whether the permission question at the first check is acceptable in practice.
11. Whether leaving out `fullScreenAuxiliary` hides a `canJoinAllSpaces` panel at this window level in a full-screen Space. Apple's page describes only what the flag adds.
12. Keyboard shortcuts, as a whole: never run. In particular: that `RegisterEventHotKey` needs no Accessibility or Input Monitoring permission (the SDK header does not mention permissions); that macOS lets an app register Control-Option-Command-Return and Control-Option-Command-Escape; that `isOnActiveSpace` or the panel's occlusion state says "no" when the panel is hidden in a full-screen Space (if both wrongly say "yes", a shortcut could answer a card the user cannot see; if either wrongly says "no" on a normal Space, the shortcuts never act).
13. The look of the dismiss button and of the shortcut line on a real screen. The dismiss button is in the snapshots; the shortcut line is not, because snapshot mode registers no shortcuts.
14. Motion. The still states are checked with snapshot mode. The open and close animation was accepted on a real screen (2026-12-30). The finished note appearing and scrolling content can only be judged on a real screen and are not yet confirmed.

Codex (milestone 3). Nothing below was run: no `codex` CLI was available and `~/.codex` was off limits. The test fixtures are written from the documented fields, not captured from a real run.

15. Whether the install works as written: that `codex plugin marketplace add` accepts Skerry's folder (a marketplace file at `.agents/plugins/marketplace.json` with one local plugin), that `codex plugin add skerry@skerry` installs it without a question on the terminal, and that a plugin with only `.codex-plugin/plugin.json`, `hooks/hooks.json`, and a binary is accepted. The marketplace entry's `category` ("Productivity") and `policy.authentication` ("ON_INSTALL") are the documentation's example values; their other allowed values were not listed.
16. Whether the Codex CLI loads hooks from a plugin installed this way. The hooks page says an enabled plugin's hooks load and are reviewed with `/hooks` in the CLI; the packaging page says "Lifecycle hooks are supported for plugins installed manually in Codex desktop". If the CLI does not load them, Codex support shows nothing, and the fallback is to show the user the lines for `~/.codex/hooks.json` to add by hand.
17. Whether `${PLUGIN_ROOT}` is expanded in a hook command written with double quotes (the documentation's example is unquoted; its other examples show that commands run through a shell), and whether the copied hook binary keeps its executable bit in Codex's plugin cache.
18. Whether Codex closes the hook's stdin after the JSON object. The hook reads to end of file, as it does for Claude Code.
19. Whether `async` hooks receive the same payload and whether Codex objects to a hook that prints nothing for `Stop` and `SubagentStop` (the page says exit 0 with no output is success, and also that these two "expect JSON on stdout").
20. Whether Codex's own prompt is really absent while a `PermissionRequest` hook waits, and what Codex does when that hook reaches the 600 s default timeout. The hand-back rules in 4.9 follow from the first; if Codex shows its prompt at the same time, they are unnecessary but harmless.
21. Whether the status message is shown in the Codex terminal while the hook waits.
22. Whether the island counts as visible (`isOnActiveSpace` and occlusion state, point 12) when a Codex request arrives. A wrong "no" hands every Codex request back, so no Codex card ever shows; a wrong "yes" in a full-screen Space holds Codex for up to 600 s. A request that arrives as the very first event after Skerry starts may also be handed back, because the panel has no size yet.
23. Which process is Codex: the rule "file name starts with `codex`" is a guess, since the documentation does not name the process. If it never matches, Codex sessions have no `pid` and no tty: they are removed only by `SessionEnd`, dismissal, or auto-archive, and jump-back stops at the app. If the hook's parent is a long-lived Codex service instead of the terminal program, the tty is missing in the same way.
24. Whether Codex hooks inherit `__CFBundleIdentifier`, `TERM_PROGRAM`, `TMUX`, and `TMUX_PANE` from the terminal. The documentation states only the working directory and the plugin variables.
25. The shape of `tool_input` beyond what the page states (`command` for `Bash` and `apply_patch`, optional `description`), and the tool name of a "managed-network approval". Anything else is shown as JSON.
26. What `/clear` and a forked or resumed conversation do to `session_id`. If a new id starts without a `SessionEnd` for the old one, the old row stays until it is archived, dismissed, or Codex exits.
27. Whether `agent_id` is present on a subagent's `PermissionRequest` in the released Codex. It is in the `main` branch schema but not in the page's field table. Without it the request still shows, on the same session, without the subagent label.
28. The exact shape of `codex plugin list --json`. The page names the arrays and the entry fields; the parser needs `installed`, `name`, `marketplaceName`, and optionally `enabled`.
29. Where Homebrew and npm put `codex`. The pages give the install commands only; `/opt/homebrew/bin` and `/usr/local/bin` are the usual places, and `~/.local/bin` is read from the installer script.
30. Sessions run from the ChatGPT desktop app. The documentation says plugin hooks run there too, so such sessions may appear in the island; what their terminal fields hold is unknown.

Cursor (milestone 4). Nothing below was run: no Cursor was available and `~/.cursor` was off limits. The test fixtures are written from the documented fields, not captured from a real run.

31. Whether the documentation at `docs.grok.com` describes the Cursor app a user has installed today. It is where cursor.com sends every documentation link, and it keeps Cursor's file and variable names, but an older Cursor may differ in events and fields.
32. Whether the hook command runs as written. The page says a command may be "a shell string"; it does not name the shell or show a quoted path with a space in it. Skerry's path contains "Application Support" and is in double quotes. If the quoting is not honoured, no Cursor event arrives and the Hooks tab shows the error.
33. What Cursor does with the hook's output. `{"continue":true}` for `beforeSubmitPrompt` and `{}` for the others are read from the output tables; the page does not show a hook that returns `{}`, and does not say whether `stop` is waited for. If `{}` were rejected for `stop`, the page's rule for a failed hook applies and the turn proceeds.
34. How long the prompt is held. `beforeSubmitPrompt` runs before the request is sent, so each prompt waits for the hook: a few milliseconds when Skerry answers, at most 0.6 s when it does not. Never measured.
35. Whether `conversation_id` is in the `sessionStart`, `stop`, and `sessionEnd` payloads (the common table says every hook has it; the event sections do not repeat it), and whether one `conversation_id` covers what a user calls a session. If a new id starts without a `sessionEnd`, the old row stays until archived or dismissed.
36. Whether `stop` fires once per turn, and whether `aborted` means the user cancelled. The page says only "Called when the agent loop ends."
37. Whether hooks that run inside a subagent carry the subagent's own `conversation_id`. If they do, a subagent's `stop` shows as a separate finished row.
38. Which bundle identifier the hook inherits. Started from the Dock or Finder it should be the app's own; started from a terminal command it may be the terminal's, and the jump then goes to the terminal. The app's identifier is not in the documentation, so Skerry cannot check it.
39. Whether `sessionEnd` fires when a chat is closed, when the window closes, or only when the app quits, and so how long Cursor rows stay.
40. Whether the Terminal UI (`grok`) runs Skerry's lines from `~/.cursor/hooks.json`. Its page says `.cursor/hooks.json` is read "as well" and does not say with which payload. If it does, with its own field names (`hookEventName`, `sessionId`), Skerry's decoder ignores those events; if it sends Cursor's field names, such sessions show as Cursor sessions.
41. The look of the settings window with four agents: the Doctor grid, the buttons under each agent, the scrolling text, and the hook lines. The window cannot be drawn in the build sandbox.

OpenCode (milestone 4). Nothing below was run against a real OpenCode: none was available and `~/.config/opencode` was off limits. The test fixtures are written from the published API description, not captured from a real run.

42. Whether OpenCode loads the file at all: that a single `.js` file in `~/.config/opencode/plugins/` can import `@opencode/plugin` with no `package.json` beside it (the pages show the import only inside packages), and what OpenCode does when a plugin fails to load. If the import does not resolve, OpenCode support shows nothing; whether OpenCode then reports an error on every start is unknown.
43. Which JavaScript runtime runs server plugins and whether `node:child_process` is available there. The pages name no runtime; the file was run under Node only.
44. Whether `ctx.event.subscribe` yields events in the shape of the published API description (`type`, `data.sessionID`, `location`). The plugin pages show only `event.type`.
45. Whether `location.directory` is the name of the field: `Location.Ref` was not in the parts of the description that could be read; `directory` is how the plugin pages describe `ctx.location`. If it is wrong, OpenCode rows have no folder and are titled "OpenCode".
46. Whether `session.execution.started` and its three endings fire once per user prompt, and whether `superseded` (a reason for `interrupted`) arrives before or after the next `started`. If after, a running session shows as idle until its next event.
47. Whether a subagent's child session sends execution events of its own. If so each subagent shows as a row that runs and finishes. The fix would be to subscribe to `session.created`, remember each `parentID` in the plugin, and count such sessions on the parent.
48. Whether setting `effect` to `allow` in the `evaluate` callback is final (no prompt follows) and whether the callback may take minutes. The page's own example waits for a model call; it gives no limit.
49. What `resources` and `metadata` hold for each action beyond `shell` (the command). An edit's card shows whatever `resources` lists, which may be a path or a pattern and not the change itself.
50. Whether the stream ends when a plugin reloads or the server restarts mid-session, and whether the cleanup function's `dispose()` is the registration's method name (the page says a hook "returns a `Registration` you can dispose"). The plugin calls it only if it exists.
51. Which process is OpenCode's server and what it inherits. The rule "file name starts with `opencode`" is a guess; with an npm or Bun install the server may run as `node` or `bun`, and then sessions have no `pid` and leave only when deleted, archived, dismissed, or auto-archived. Whether the server carries a `__CFBundleIdentifier`, and whose, is unknown.
52. Where Homebrew and npm put `opencode`, and whether the Homebrew formula `opencode-v2` installs a binary of that name. Doctor's "CLI found" line looks in `~/.opencode/bin`, `/opt/homebrew/bin`, and `/usr/local/bin`; the Install button does not depend on it.
53. OpenCode Desktop. The pages say it loads plugins from `~/.config/opencode/plugins`; whether Skerry's server plugin runs there, and what such sessions look like, is unknown.
54. What an OpenCode V1 installation does with `skerry.js` in this folder. The migration page says V2 also discovers the V1 folder name; it does not say which folders V1 reads.

Distribution (milestone 5). Nothing below was run: there is no Developer ID identity, no notary credential, no tap, and no release, `swift build` does not work in the build sandbox, and the app cannot be launched there.

55. Whether `scripts/release.sh build` works: that `swift build -c release --triple x86_64-apple-macosx` cross-compiles with the Command Line Tools alone (the same sources did compile for `x86_64` with `swiftc` directly), where each build puts its binaries (on the build machine `--show-bin-path` names the same folder for both architectures, which is why the script copies the binaries out after each build and checks their architecture), and whether the second build is confused by the first one's intermediate files.
56. Signing with a Developer ID identity, the secure timestamp, and everything about the notary service: whether the submission is accepted, how long `--wait` takes, and whether `notarytool submit --wait` exits with an error when Apple refuses a submission. The script does not depend on that: `stapler staple` is its gate.
57. `spctl --assess` on the stapled bundle. It could not be run at all (sandbox), so its output for an accepted app is not known here.
58. Whether the Apple events entitlement is needed, and whether it is enough. Apple's pages describe an app that sends Apple events itself; Skerry's are sent by a child `osascript`. Open: whether macOS attributes them to Skerry, whether the permission question then shows Skerry's name and the sentence from `Info.plist`, and whether the tab jump and the front-tab check work under the hardened runtime. Under `swift run Skerry` the app is a child of a terminal, so macOS may have recorded the permission against that terminal; the bundled app may then ask again under its own name.
59. The bundled app as a whole: it was never launched. Open: that it starts as an agent app with no Dock icon and no flash of one, that the island draws at full resolution without an `NSHighResolutionCapable` key, that the settings window comes to the front, and that the hook is found in `Contents/MacOS`.
60. Gatekeeper and the hook's copies. The app copies `skerry-hook` out of the bundle (4.1), and the agents run those copies. A ticket cannot be stapled to a lone executable. Open: whether a copy made from an app that was downloaded with a quarantine mark carries that mark, and whether macOS then checks or blocks it when an agent starts it. If it does, the hooks fail and, by hard rule 2, the agents carry on without Skerry.
61. The bundled app's user defaults: that the file is `~/Library/Preferences/io.github.ok2ju.skerry.plist` (the cask's `zap` names it), and where the settings made under `swift run Skerry` are kept. No Skerry file was found in `~/Library/Preferences` on the build machine.
62. What macOS creates by itself for the bundle identifier (caches, saved window state, URL-loading storage). The update check uses a session that is documented to keep nothing on disk; whether a folder appears anyway was not observed. `brew generate-zap skerry` after a first install shows what to add to `zap`.
63. The cask, as a whole: no `brew` command was run. In particular: that `:sonoma` is the release symbol for macOS 14 (the Cookbook's examples use other releases and refer to a class list that was not read); that `zap trash:` accepts a path outside `~/Library` (`~/.config/opencode/plugins/skerry.js`); that the heredoc form of `caveats` is accepted; that `desc` meets Homebrew's description rules (a separate page, not read); that `brew audit` passes; that `brew install ok2ju/tap/skerry` works for a cask as the pages show for formulae, and what the trust question looks like; that `uninstall quit:` reaches an agent app.
64. The address of a release asset. The cask uses `https://github.com/ok2ju/skerry/releases/download/v<version>/Skerry-<version>.zip`. GitHub's page on linking documents `/releases/latest` and `/releases/latest/download/<name>`; the form with a tag was not on the pages read. The release guide has the owner compare the asset's link with the cask's `url`.
65. The update check against GitHub: never sent. Open: that the answer for a real release has `tag_name` as documented, that the `X-GitHub-Api-Version` value `2022-11-28` (from the documentation's examples) is still accepted, how the request behaves behind a proxy, and the look of the new line in the settings window, which cannot be drawn in the sandbox.
66. Whether Codex and Claude Code keep running their own older copy of the hook after an update that changes it (4.9 says so for Codex). An update through Homebrew replaces the app; the copies in Skerry's folder are refreshed at the next launch, the agents' own copies are not.

## 10. Decisions

- Licence: MIT (`LICENSE`).

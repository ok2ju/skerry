# Skerry: specification

Status: milestone 1 runs against real Claude Code sessions (confirmed 2026-12-30: island, approval card, Allow, Deny, Answer in terminal, session removal on exit). Milestone 2 is implemented and compiles. Open on hover and the open and close animation were confirmed on screen (2026-12-30). Nothing else in milestone 2 has been seen on a real screen: the tab jumps, the finished note, staying closed for a watched session, hiding over full-screen apps, dismissal, auto-archive, and the keyboard shortcuts were built in a sandbox that cannot show a window or run an agent. Milestone 3 (Codex) is implemented and compiles; it was written from OpenAI's documentation alone and has never received an event from a real Codex session (4.9). Section 9 lists what is still unverified.

## 1. Goal

Skerry is a native macOS app that sits in the notch (or at the top centre of a display without a notch) and shows the state of local AI coding agent sessions. It lets the user approve or deny a permission request without switching windows, and it brings the right terminal or editor to the front on click.

## 2. Hard rules

These come from the failure reports against the upstream project. A change that breaks one of them is a bug.

1. **Event-driven only.** No timers that run `ps`, `lsof`, `git`, or scan transcript folders. State changes only when a hook event arrives or a watched process exits.
2. **The hook never delays or breaks the agent.** If Skerry is not running, is slow, or crashes, the hook exits 0 with empty output and the agent behaves as if Skerry were not installed.
3. **No edits to hook sections of agent configuration.** Claude Code and Codex hooks ship as plugins, installed by each agent's own command-line tool. A hook the user removed is never reinstalled without a new explicit action. Skerry never approves its own hooks on the user's behalf (4.9).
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
| M4 | Cursor, OpenCode. |
| M5 | Signing, notarization, own Homebrew tap, update mechanism. |

Out of scope: iOS and Watch apps, status line takeover, replying to the agent from the island, usage dashboards, remote (SSH) agents, agents and terminals outside the lists above, automatic approval rules.

Codex's hook interface was read from OpenAI's documentation at the start of M3; 4.9 records what it says. The hook interfaces of Cursor and OpenCode must be read from each vendor's documentation at the start of M4. Nothing in this document asserts how they work.

## 4. Architecture

One Swift package, macOS 14 or later, no third-party dependencies in M1.

| Target | Kind | Role |
|---|---|---|
| `SkerryCore` | library | Envelope types, the list of agents, one payload decoder per agent, the shared session state reducer, bridge server, plugin file generation. No AppKit. |
| `skerry-hook` | executable | Invoked by the agent's hook. Reads stdin, forwards one envelope, optionally waits for a decision. |
| `Skerry` | executable (app) | AppKit panel with SwiftUI content, settings, Doctor page. |

```
Claude Code ─┐
             ├─hook──▶ skerry-hook ──Unix socket──▶ BridgeServer ──▶ SessionStore ──▶ notch UI
Codex ───────┘             ▲                             │
                           └──── decision (one line) ◀───┘   (PermissionRequest only)
```

Agents are a closed list (`Agent`: `claude`, `codex`). Each agent has its own payload decoder, which turns a raw hook payload into the shared `SessionEvent`; everything after that (reducer, list, cards, jump) is the same code for every agent. What differs per agent is written as a `switch` over `Agent`, so the compiler names every place a new agent has to be handled: payload decoding, the hook's permission output, which ancestor process is the agent, where its command-line tool is looked for, and the install and removal commands.

### 4.1 Files Skerry owns

Everything lives under `~/Library/Application Support/Skerry/`:

- `bridge.sock`: Unix domain socket. Directory mode 0700, socket mode 0600.
- `marketplace/.claude-plugin/marketplace.json`: local directory marketplace named `skerry`.
- `marketplace/plugins/skerry/.claude-plugin/plugin.json`, `hooks/hooks.json`, `bin/skerry-hook`: the plugin. The hook binary is copied into the plugin, so hook commands do not depend on where `Skerry.app` is. The app refreshes the copy at launch when its version differs.
- `codex-marketplace/.agents/plugins/marketplace.json`: local marketplace root for Codex, also named `skerry`.
- `codex-marketplace/plugins/skerry/.codex-plugin/plugin.json`, `hooks/hooks.json`, `bin/skerry-hook`: the Codex plugin, with its own copy of the hook binary (4.9). The two agents get separate folders so that neither tool reads a manifest written for the other.

Skerry writes no other file. Its settings (six on/off choices, 4.7) are kept by the macOS user defaults system, and "Remove everything" does not clear them. Installing the plugin makes the `claude` CLI add two entries to the user's Claude settings (`enabledPlugins`, `extraKnownMarketplaces`) and its own records under `~/.claude/plugins/`; the first-run screen states this before the user confirms. Installing the Codex plugin makes the `codex` CLI record the marketplace and the plugin in Codex's own configuration (`~/.codex/config.toml`) and copy the plugin to `~/.codex/plugins/cache/skerry/skerry/local/`; the screen states this too. Skerry itself writes nothing under `~/.claude` or `~/.codex` and reads no configuration file there.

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

- `agent` is `claude` or `codex`: the first argument of `skerry-hook`. With any other name the hook forwards nothing and exits 0.
- `pid` is the agent process: the nearest ancestor of the hook (at most six levels up) that looks like the agent. For `claude`: the executable path contains `claude` or ends in `/node`. For `codex`: the executable's file name starts with `codex`. It is omitted when none matches. The app ends a session when this process exits, so a wrong guess would drop a live session, while an omitted `pid` only costs crash detection.
- `terminal` fields are read from the hook's inherited environment (`__CFBundleIdentifier`, `TERM_PROGRAM`, `TMUX_PANE`, `ITERM_SESSION_ID`, and the socket path from `TMUX` as `tmuxSocket`) and from the agent process's controlling terminal. Every field is optional.
- The raw payload is decoded in `SkerryCore`, not in the hook, so the hook binary rarely changes.

App to hook, only when the payload's `hook_event_name` is `PermissionRequest`, at most one line:

```json
{"decision":"allow"}
{"decision":"deny","message":"Denied from Skerry"}
{"decision":"passthrough"}
```

The hook maps this to the agent's documented output. Claude Code and Codex document the same shape for `PermissionRequest`:

- allow: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}`
- deny: `{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"…"}}}`
- passthrough, closed connection, malformed reply, or any error: empty stdout, exit 0.

A closed connection means "request withdrawn" in both directions. If the hook process dies (Claude Code cancelled it, the user answered in the terminal, the session ended), the app removes the card. If the app quits, the hook exits silently.

### 4.4 Hook CLI behaviour

- Connect timeout 300 ms. Write timeout 300 ms. On failure: exit 0, empty stdout.
- Async events: write the line, close, exit. No read.
- `PermissionRequest`: write, then block on read until a reply line or end of file.
- Ignores `SIGPIPE`. Never writes to stderr in normal operation. Always exits 0.
- stdin that is not JSON, or is larger than 4 MB, is not forwarded (exit 0).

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
- Finished note: when a turn ends or fails and the island is collapsed, one line (light, title, "finished" or "failed") shows under the notch for 3 s. One delayed dismissal, no repeating timer. Setting: "Show a short note when a session finishes" (default on).
- Rows show the last prompt while a session runs and the agent's last message once it stops (first line only), else the folder. Finished and failed rows show the clock time, not a relative time, so nothing has to tick.
- Approval cards name the action in the user's words ("Run command", "Edit file", "Write file", "Read file", "Fetch page", "Search the web"; other tools by name), show the agent's own one-line reason when given, and for file changes list the text taken out and put in (first 4000 characters of each, first 80 lines shown).
- Motion: the island is one black container (spring, response 0.3, damping 0.82). The header is always in it; opening inserts the session list below, and the container's background and outline animate from the old bounds to the new ones while the list fades in. Nothing is swapped, so the desktop never shows through. Once open, the header's light and count fade out, because each row carries its own light. Nothing animates on its own. With Reduce Motion on, the change is a 0.12 s ease. The panel grows at once to the final size, plus 8 pt of room for the spring's overshoot, and shrinks 0.4 s after a close.
- Sizes come from one layout pass. No view measures itself and feeds the result back into state: that caused the island to grow in visible steps. Content taller than its limit (560 pt for the list, 170 pt for a card's text) scrolls; the choice between plain and scrolling content is made by the layout, not by a measurement.
- Without a notch, the collapsed island shows only the light, centred, unless a session needs the user.
- Snapshot mode: `Skerry --snapshot <folder>` draws the island with sample sessions into PNG files and exits. It needs no display. It shows the still states only (collapsed, finished note, open, approval cards, with and without a notch); motion and scrolling content cannot be drawn this way.
- Row summaries skip blank lines and lines that start with `<` (injected markup), and show the first remaining line.
- Sessions of every agent share one list. A row's tooltip starts with the agent's name ("Claude Code", "Codex"); nothing else in the row depends on the agent.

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
- First run: lists the files and commands from 4.1, 4.2, and 4.9 and asks before installing. There is one Install button per agent; nothing is installed for an agent until its button is clicked. The window opens by itself at launch only while no agent has the plugin installed.
- Doctor: per agent, whether the CLI was found, plugin installed, hook binary present and current, time of last event.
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

## 6. Security

- The socket is reachable only by the same user. A process of that user can already act as the user, so events are not authenticated.
- A decision travels only on the connection the requesting hook opened. Another process cannot answer someone else's request.
- "Allow" is sent only on a click in the card, or on the allow shortcut once the user has turned shortcuts on (4.7 lists the conditions). There is no auto-approve.
- Values sent to `tmux` and `osascript` (pane id, tty) are validated and passed as arguments. Script text is constant.
- Payload text is displayed, never executed or interpolated into a shell command.
- Codex's hook trust review belongs to the user. Skerry never bypasses it and never records trust for its own hooks (4.9).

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

## 10. Decisions

- Licence: MIT (`LICENSE`).

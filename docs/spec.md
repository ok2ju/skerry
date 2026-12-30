# Skerry: specification

Status: milestone 1 runs against real Claude Code sessions (confirmed 2026-12-30: island, approval card, Allow, Deny, Answer in terminal, session removal on exit). Milestone 2 is implemented and compiles. Open on hover and the open and close animation were confirmed on screen (2026-12-30). Nothing else in milestone 2 has been seen on a real screen: the tab jumps, the finished note, staying closed for a watched session, hiding over full-screen apps, dismissal, auto-archive, and the keyboard shortcuts were built in a sandbox that cannot show a window or run an agent. Section 9 lists what is still unverified.

## 1. Goal

Skerry is a native macOS app that sits in the notch (or at the top centre of a display without a notch) and shows the state of local AI coding agent sessions. It lets the user approve or deny a permission request without switching windows, and it brings the right terminal or editor to the front on click.

## 2. Hard rules

These come from the failure reports against the upstream project. A change that breaks one of them is a bug.

1. **Event-driven only.** No timers that run `ps`, `lsof`, `git`, or scan transcript folders. State changes only when a hook event arrives or a watched process exits.
2. **The hook never delays or breaks the agent.** If Skerry is not running, is slow, or crashes, the hook exits 0 with empty output and the agent behaves as if Skerry were not installed.
3. **No edits to hook sections of agent configuration.** Claude Code hooks ship as a plugin. A hook the user removed is never reinstalled without a new explicit action.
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
| M3 | Codex. |
| M4 | Cursor, OpenCode. |
| M5 | Signing, notarization, own Homebrew tap, update mechanism. |

Out of scope: iOS and Watch apps, status line takeover, replying to the agent from the island, usage dashboards, remote (SSH) agents, agents and terminals outside the lists above, automatic approval rules.

The hook interfaces of Codex, Cursor, and OpenCode must be read from each vendor's documentation at the start of M3 and M4. Nothing in this document asserts how they work.

## 4. Architecture

One Swift package, macOS 14 or later, no third-party dependencies in M1.

| Target | Kind | Role |
|---|---|---|
| `SkerryCore` | library | Envelope types, Claude payload decoding, session state reducer, bridge server, plugin file generation. No AppKit. |
| `skerry-hook` | executable | Invoked by the agent's hook. Reads stdin, forwards one envelope, optionally waits for a decision. |
| `Skerry` | executable (app) | AppKit panel with SwiftUI content, settings, Doctor page. |

```
Claude Code ──hook──▶ skerry-hook ──Unix socket──▶ BridgeServer ──▶ SessionStore ──▶ notch UI
                          ▲                             │
                          └──── decision (one line) ◀───┘   (PermissionRequest only)
```

### 4.1 Files Skerry owns

Everything lives under `~/Library/Application Support/Skerry/`:

- `bridge.sock`: Unix domain socket. Directory mode 0700, socket mode 0600.
- `marketplace/.claude-plugin/marketplace.json`: local directory marketplace named `skerry`.
- `marketplace/plugins/skerry/.claude-plugin/plugin.json`, `hooks/hooks.json`, `bin/skerry-hook`: the plugin. The hook binary is copied into the plugin, so hook commands do not depend on where `Skerry.app` is. The app refreshes the copy at launch when its version differs.

Skerry writes no other file. Its settings (six on/off choices, 4.7) are kept by the macOS user defaults system, and "Remove everything" does not clear them. Installing the plugin makes the `claude` CLI add two entries to the user's Claude settings (`enabledPlugins`, `extraKnownMarketplaces`) and its own records under `~/.claude/plugins/`; the first-run screen states this before the user confirms.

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

- `pid` is the agent process: the nearest ancestor of the hook (at most six levels up) whose executable path contains `claude` or ends in `/node`. It is omitted when none matches. The app ends a session when this process exits, so a wrong guess would drop a live session, while an omitted `pid` only costs crash detection.
- `terminal` fields are read from the hook's inherited environment (`__CFBundleIdentifier`, `TERM_PROGRAM`, `TMUX_PANE`, `ITERM_SESSION_ID`, and the socket path from `TMUX` as `tmuxSocket`) and from the agent process's controlling terminal. Every field is optional.
- The raw payload is decoded in `SkerryCore`, not in the hook, so the hook binary rarely changes.

App to hook, only when the payload's `hook_event_name` is `PermissionRequest`, at most one line:

```json
{"decision":"allow"}
{"decision":"deny","message":"Denied from Skerry"}
{"decision":"passthrough"}
```

The hook maps this to Claude Code's documented output:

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
- First run: lists the files and commands from 4.1 and 4.2 and asks before installing.
- Doctor: per agent, whether the CLI was found, plugin installed, hook binary present and current, time of last event.
- Look: see 4.8. No theme setting.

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

## 6. Security

- The socket is reachable only by the same user. A process of that user can already act as the user, so events are not authenticated.
- A decision travels only on the connection the requesting hook opened. Another process cannot answer someone else's request.
- "Allow" is sent only on a click in the card, or on the allow shortcut once the user has turned shortcuts on (4.7 lists the conditions). There is no auto-approve.
- Values sent to `tmux` and `osascript` (pane id, tty) are validated and passed as arguments. Script text is constant.
- Payload text is displayed, never executed or interpolated into a shell command.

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

## 8. References

Claude Code documentation, read 2026-12-30:

- Hooks: https://code.claude.com/docs/en/hooks and https://code.claude.com/docs/en/hooks-guide
- Plugin manifest: https://code.claude.com/docs/en/plugins/manifest-reference
- Plugin CLI: https://code.claude.com/docs/en/plugins/cli-reference
- Plugin loading: https://code.claude.com/docs/en/plugins/loading
- Marketplaces: https://code.claude.com/docs/en/plugin-marketplaces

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

## 10. Decisions

- Licence: MIT (`LICENSE`).

import SwiftUI
import SkerryCore

/// First-run disclosure, Doctor, and removal, in one window.
struct SetupView: View {
    let model: AppModel
    // Written as State storage, not `@State`: in the macOS 27 SDK `@State` is a macro whose plugin ships only with Xcode,
    // and this package must build with the Command Line Tools alone.
    let confirmingRemoval = State(initialValue: false)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Doctor") {
                VStack(alignment: .leading, spacing: 6) {
                    check(model.doctor.bridgeError == nil, "Bridge socket listening", model.doctor.bridgeError)
                    // One cell per agent, each with the same lines in the same order and its own install control.
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                              alignment: .leading, spacing: 14) {
                        ForEach(Agent.allCases, id: \.self) { agent in
                            report(agent).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            GroupBox("Island") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Open when the pointer rests on the island",
                           isOn: Binding(get: { model.openOnHover }, set: { model.openOnHover = $0 }))
                    Toggle("Show a short note when a session finishes",
                           isOn: Binding(get: { model.peekWhenFinished }, set: { model.peekWhenFinished = $0 }))
                    Toggle("Stay closed while you are looking at the session's terminal",
                           isOn: Binding(get: { model.quietWhenWatching }, set: { model.quietWhenWatching = $0 }))
                    Toggle("Hide over full-screen apps",
                           isOn: Binding(get: { model.hideOverFullScreen }, set: { model.hideOverFullScreen = $0 }))
                    Toggle("Remove finished sessions from the list after 30 minutes",
                           isOn: Binding(get: { model.archiveFinished }, set: { model.archiveFinished = $0 }))
                    Toggle("Allow and deny from the keyboard",
                           isOn: Binding(get: { model.approveByKeyboard }, set: { model.approveByKeyboard = $0 }))
                    Text("\(Hotkeys.allowLabel) allows and \(Hotkeys.denyLabel) denies the card that shows these keys. On a question, ⌃⌥⌘1 to ⌃⌥⌘4 choose an answer. They work only while that card is open on screen.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            GroupBox("What installing does") {
                ScrollView {
                    Text("""
                    Skerry keeps its files in ~/Library/Application Support/Skerry: a socket, and for each agent a copy of its hook. Nothing is installed for an agent until you click its button.
                    Claude Code: Install runs "claude plugin marketplace add" and "claude plugin install skerry@skerry --scope user". Claude Code then records the plugin in its own settings (enabledPlugins, extraKnownMarketplaces) and under ~/.claude/plugins. No hook is written into your settings.json. Sessions that are already running pick the plugin up after a restart or /reload-plugins.
                    Codex: Install runs "codex plugin marketplace add" and "codex plugin add skerry@skerry". Codex then records the plugin in its own configuration (~/.codex/config.toml) and keeps a copy under ~/.codex/plugins. No hook is written into your hooks.json or config.toml. Codex runs a plugin's hooks only after you approve them: start a new Codex session, open /hooks, and trust the Skerry hooks. Skerry cannot do this for you.
                    While a Codex request waits for your answer in the island, Codex does not show its own prompt. "Answer in terminal" brings it up, and Codex stops waiting by itself after 10 minutes. Codex reports no failed turns and no "needs input".
                    OpenCode: Install writes one file, \(OpenCodePlugin.file.path), which OpenCode loads as a plugin. It is the only file Skerry keeps outside its own folder, and nothing is written into your opencode.json. A request waits in the island the same way as for Codex, for at most 10 minutes, and only when OpenCode's rules say "ask". OpenCode rows are named after their folder, have no "needs input", and a click brings the app that runs OpenCode's server to the front, not a tab.
                    Cursor: Cursor reads hooks only from your own file, \(CursorHooks.userFile.path), and Skerry does not write into it. "Copy Cursor hooks" puts the lines below on the clipboard; save them as that file, or add the four entries to the "hooks" object you already have. Doctor reads the file to see whether they are there. Cursor has no event for its own permission prompt, so there is no approval card for Cursor: its rows show idle, running, finished, and failed, and a click brings Cursor to the front.
                    Remove everything undoes the two plugin commands, deletes the OpenCode plugin file and the Skerry folder, and quits. It cannot take the lines out of Cursor's hooks file: delete them yourself.
                    """)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(CursorHooks.snippet(hook: Agent.cursor.hookBinary(in: Paths.marketplace(for: .cursor))))
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)
                }
                .frame(height: 200)
                .padding(4)
            }
            HStack {
                Button("Check again") { Task { await model.refreshDoctor() } }
                    .disabled(model.busy)
                Spacer()
                Button("Remove everything…", role: .destructive) { confirmingRemoval.wrappedValue = true }
                    .disabled(model.busy)
            }
            // Asks GitHub only on this click. Nothing is downloaded or installed.
            HStack(alignment: .firstTextBaseline) {
                Text("Skerry \(AppVersion.current.description)")
                Button("Check for updates") { Task { await model.checkForUpdates() } }
                    .disabled(model.checkingForUpdates)
                if let outcome = model.updateOutcome {
                    Text(UpdateCheck.message(outcome))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .available = outcome { Link("Release page", destination: UpdateCheck.releasePage) }
                }
            }
            if !model.commandLog.isEmpty {
                ScrollView {
                    Text(model.commandLog)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 90)
            }
        }
        .padding(20)
        .frame(width: 680)
        .confirmationDialog("Remove the Skerry plugins from Claude Code, Codex, and OpenCode, delete Skerry's folder, and quit? Skerry's lines in Cursor's hooks file stay until you delete them.",
                            isPresented: confirmingRemoval.projectedValue) {
            Button("Remove everything", role: .destructive) { Task { await model.removeEverything() } }
        }
    }

    /// Doctor's findings for one agent: CLI, hook copy, integration, the time of its last event, and its install control.
    private func report(_ agent: Agent) -> some View {
        let found = model.doctor[agent]
        let name = agent.displayName
        let noEventYet = found.pluginInstalled && model.lastEventAt[agent] == nil
        // Where the tool or folder was looked for, what the integration is called, and what to say before the first event.
        let looked: String, integration: String, hint: String?, button: String
        switch agent {
        case .claude:
            looked = "Looked in: \(agent.cliSearchPaths.joined(separator: ", "))"
            integration = "\(name) plugin installed"
            hint = nil
            button = "Install \(name) plugin"
        case .codex:
            looked = "Looked in: \(agent.cliSearchPaths.joined(separator: ", "))"
            integration = "\(name) plugin installed"
            // Codex does not run a plugin's hooks until the user trusts them, and Skerry cannot see whether that happened.
            hint = noEventYet ? "No event yet. Codex runs the hooks only after you trust them: open /hooks in Codex." : nil
            button = "Install \(name) plugin"
        case .cursor:
            looked = "No ~/.cursor folder"
            integration = "Skerry hooks in ~/.cursor/hooks.json"
            hint = found.pluginInstalled ? nil : "Missing: \(found.missingEvents.joined(separator: ", ")). Skerry does not write this file."
            button = "Copy Cursor hooks"
        case .opencode:
            looked = "Looked in: \(agent.cliSearchPaths.joined(separator: ", ")). Not needed to install."
            integration = "\(name) plugin file present and current"
            hint = nil
            button = "Install \(name) plugin"
        }
        // The two plugins are installed by the agent's own tool; the other two controls need no tool.
        let needsCLI = agent == .claude || agent == .codex
        return VStack(alignment: .leading, spacing: 6) {
            check(found.cliPath != nil, agent == .cursor ? "Cursor settings folder found" : "\(name) CLI found",
                  found.cliPath ?? looked)
            check(found.hookCurrent, "Hook binary present and current",
                  agent == .codex ? "Skerry's copy. Codex runs the copy it made when the plugin was installed." : nil)
            check(found.pluginInstalled, integration, hint)
            Text("Last event: \(model.lastEventAt[agent]?.formatted(date: .omitted, time: .standard) ?? "none since launch")")
                .foregroundStyle(.secondary)
            Button(button) { Task { await model.install(agent) } }
                .disabled(model.busy || found.pluginInstalled || (needsCLI && found.cliPath == nil))
        }
    }

    /// State is carried by the symbol and the text, not by colour alone.
    private func check(_ ok: Bool, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? .green : .red)
                .accessibilityLabel(ok ? "OK" : "Problem")
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}

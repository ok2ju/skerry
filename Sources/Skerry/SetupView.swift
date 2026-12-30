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
                    // One column per agent, in the same order, so the two can be compared line by line.
                    HStack(alignment: .top, spacing: 16) {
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
                    Text("\(Hotkeys.allowLabel) allows and \(Hotkeys.denyLabel) denies the card that shows these keys. They work only while that card is open on screen.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            GroupBox("What installing does") {
                Text("""
                Skerry keeps its files in ~/Library/Application Support/Skerry: a socket, and one plugin per agent with a copy of its hook. Nothing is installed for an agent until you click its Install button.
                Claude Code: Install runs "claude plugin marketplace add" and "claude plugin install skerry@skerry --scope user". Claude Code then records the plugin in its own settings (enabledPlugins, extraKnownMarketplaces) and under ~/.claude/plugins. No hook is written into your settings.json. Sessions that are already running pick the plugin up after a restart or /reload-plugins.
                Codex: Install runs "codex plugin marketplace add" and "codex plugin add skerry@skerry". Codex then records the plugin in its own configuration (~/.codex/config.toml) and keeps a copy under ~/.codex/plugins. No hook is written into your hooks.json or config.toml. Codex runs a plugin's hooks only after you approve them: start a new Codex session, open /hooks, and trust the Skerry hooks. Skerry cannot do this for you.
                While a Codex request waits for your answer in the island, Codex does not show its own prompt. "Answer in terminal" brings it up, and Codex stops waiting by itself after 10 minutes. Codex reports no failed turns and no "needs input", so those states appear for Claude Code only.
                Remove everything undoes these commands, deletes the Skerry folder, and quits.
                """)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            HStack {
                ForEach(Agent.allCases, id: \.self) { agent in
                    Button("Install \(agent.displayName) plugin") { Task { await model.install(agent) } }
                        .disabled(model.busy || model.doctor[agent].cliPath == nil || model.doctor[agent].pluginInstalled)
                }
                Spacer()
            }
            HStack {
                Button("Check again") { Task { await model.refreshDoctor() } }
                    .disabled(model.busy)
                Spacer()
                Button("Remove everything…", role: .destructive) { confirmingRemoval.wrappedValue = true }
                    .disabled(model.busy)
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
        .frame(width: 620)
        .confirmationDialog("Remove the Skerry plugins from Claude Code and Codex, delete Skerry's folder, and quit?",
                            isPresented: confirmingRemoval.projectedValue) {
            Button("Remove everything", role: .destructive) { Task { await model.removeEverything() } }
        }
    }

    /// Doctor's findings for one agent: CLI, hook copy, plugin, and the time of its last event.
    private func report(_ agent: Agent) -> some View {
        let found = model.doctor[agent]
        let name = agent.displayName
        // Codex does not run a plugin's hooks until the user trusts them, and Skerry cannot see whether that happened.
        let trustHint = agent == .codex && found.pluginInstalled && model.lastEventAt[agent] == nil
        return VStack(alignment: .leading, spacing: 6) {
            check(found.cliPath != nil, "\(name) CLI found",
                  found.cliPath ?? "Looked in: \(agent.cliSearchPaths.joined(separator: ", "))")
            check(found.hookCurrent, "Hook binary present and current",
                  agent == .codex ? "Skerry's copy. Codex runs the copy it made when the plugin was installed." : nil)
            check(found.pluginInstalled, "\(name) plugin installed",
                  trustHint ? "No event yet. Codex runs the hooks only after you trust them: open /hooks in Codex." : nil)
            Text("Last event: \(model.lastEventAt[agent]?.formatted(date: .omitted, time: .standard) ?? "none since launch")")
                .foregroundStyle(.secondary)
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

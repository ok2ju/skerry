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
                    check(model.doctor.claudePath != nil, "Claude Code CLI found",
                          model.doctor.claudePath ?? "Looked in: \(ClaudeCLI.searchPaths.joined(separator: ", "))")
                    check(model.doctor.hookCurrent, "Hook binary present and current", nil)
                    check(model.doctor.pluginInstalled, "Claude Code plugin installed", nil)
                    Text("Last event: \(model.lastEventAt?.formatted(date: .omitted, time: .standard) ?? "none since launch")")
                        .foregroundStyle(.secondary)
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
                Skerry keeps its files in ~/Library/Application Support/Skerry: a socket, and a Claude Code plugin with a copy of its hook.
                Install runs two commands: "claude plugin marketplace add" and "claude plugin install skerry@skerry --scope user".
                Claude Code then records the plugin in its own settings (enabledPlugins, extraKnownMarketplaces) and under ~/.claude/plugins. No hook is written into your settings.json.
                Remove everything undoes both commands, deletes the Skerry folder, and quits.
                Sessions that are already running pick the plugin up after a restart or /reload-plugins.
                """)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            HStack {
                Button("Install Claude Code plugin") { Task { await model.install() } }
                    .disabled(model.busy || model.doctor.claudePath == nil || model.doctor.pluginInstalled)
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
        .frame(width: 540)
        .confirmationDialog("Remove the Skerry plugin from Claude Code, delete Skerry's folder, and quit?",
                            isPresented: confirmingRemoval.projectedValue) {
            Button("Remove everything", role: .destructive) { Task { await model.removeEverything() } }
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

import AppKit
import Observation
import SkerryCore

struct Doctor: Equatable {
    /// What Doctor found for one agent.
    struct AgentReport: Equatable {
        /// The agent's command-line tool. For Cursor, which has none that Skerry uses: its settings folder, `~/.cursor`.
        var cliPath: String?
        var hookCurrent = false
        /// The integration is in place: plugin installed, OpenCode plugin file current, or Skerry's lines in Cursor's hooks file.
        var pluginInstalled = false
        /// Cursor only: the events that have no Skerry entry in `~/.cursor/hooks.json`.
        var missingEvents: [String] = []
    }

    var bridgeError: String?
    var agents: [Agent: AgentReport] = [:]

    subscript(agent: Agent) -> AgentReport { agents[agent] ?? AgentReport() }
    var anyPluginInstalled: Bool { agents.values.contains(where: \.pluginInstalled) }
}

/// Owns every session. State changes only here, and only from a hook event, a closed connection, or a process exit.
@MainActor @Observable
final class AppModel {
    private(set) var sessions: [Session] = [] { didSet { syncShortcuts() } }
    private(set) var expanded = false { didSet { syncShortcuts() } }
    /// A session that just finished, shown for a few seconds under the collapsed island.
    private(set) var peekID: String?
    /// The request a keyboard shortcut would answer now. Nil whenever shortcuts cannot act. Its card shows the combinations.
    private(set) var shortcutTarget: ShortcutTarget?
    var metrics = IslandMetrics()

    // Settings. Each is read once in init and saved when it changes.
    var openOnHover: Bool { didSet { defaults?.set(openOnHover, forKey: "openOnHover") } }
    var peekWhenFinished: Bool { didSet { defaults?.set(peekWhenFinished, forKey: "peekWhenFinished") } }
    var quietWhenWatching: Bool { didSet { defaults?.set(quietWhenWatching, forKey: "quietWhenWatching") } }
    var hideOverFullScreen: Bool {
        didSet {
            defaults?.set(hideOverFullScreen, forKey: "hideOverFullScreen")
            onHideOverFullScreenChange?(hideOverFullScreen)
        }
    }
    var archiveFinished: Bool { didSet { defaults?.set(archiveFinished, forKey: "archiveFinished") } }
    /// Off unless the user turns it on: no key press can allow anything by default.
    var approveByKeyboard: Bool {
        didSet {
            defaults?.set(approveByKeyboard, forKey: "approveByKeyboard")
            syncShortcuts()
        }
    }

    /// How long a finished row stays before it removes itself.
    static let archiveDelay: TimeInterval = 30 * 60

    /// Set by the island's controller, which owns the panel.
    @ObservationIgnored var onHideOverFullScreenChange: ((Bool) -> Void)?
    /// Whether the user can see the island right now. False until a panel exists, so a shortcut can never answer unseen.
    @ObservationIgnored var islandIsVisible: () -> Bool = { false }
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let hotkeys = Hotkeys()

    /// The name of each app a session runs in, by bundle identifier. Looked up once each.
    @ObservationIgnored private var appNames: [String: String] = [:]
    @ObservationIgnored private var hoverWork: DispatchWorkItem?
    @ObservationIgnored private var peekWork: DispatchWorkItem?
    /// False after a click closed the island under the pointer, until the pointer leaves; otherwise it would reopen at once.
    @ObservationIgnored private var hoverArmed = true
    private(set) var doctor = Doctor()
    private(set) var busy = false
    private(set) var commandLog = ""
    /// When each agent last sent an event Skerry understood. For Codex this is the only sign that its hooks are trusted and run.
    private(set) var lastEventAt: [Agent: Date] = [:]
    /// What the last "Check for updates" click found. Nil until the first click.
    private(set) var updateOutcome: UpdateCheck.Outcome?
    private(set) var checkingForUpdates = false

    @ObservationIgnored private let server = BridgeServer(socketPath: Paths.socketPath)
    /// Which session each open permission request belongs to.
    @ObservationIgnored private var requestOwner: [UUID: String] = [:]
    @ObservationIgnored private var watchers: [String: (pid: Int32, source: DispatchSourceProcess)] = [:]

    private var bundledHook: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "skerry-hook")
    }

    // MARK: Lifecycle

    /// `defaults` is nil in snapshot mode: every setting takes its default and nothing is saved.
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        func stored(_ key: String, _ fallback: Bool) -> Bool { defaults?.object(forKey: key) as? Bool ?? fallback }
        openOnHover = stored("openOnHover", true)
        peekWhenFinished = stored("peekWhenFinished", true)
        quietWhenWatching = stored("quietWhenWatching", true)
        hideOverFullScreen = stored("hideOverFullScreen", true)
        archiveFinished = stored("archiveFinished", true)
        approveByKeyboard = stored("approveByKeyboard", false)
        hotkeys.onPress = { [weak self] kind in self?.shortcut(kind) }
        hotkeys.onFailure = { [weak self] reason in self?.commandLog += "Keyboard shortcuts are off: \(reason)\n" }
    }

    func start() {
        do {
            try FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            // Server callbacks arrive on its queue; main.async keeps them in order.
            server.onEnvelope = { [weak self] id, envelope in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(id, envelope) } }
            }
            server.onClose = { [weak self] id in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.resolve(id) } }
            }
            try server.start()
        } catch BridgeError.alreadyRunning {
            NSApp.terminate(nil)   // another Skerry owns the socket
        } catch {
            doctor.bridgeError = "\(error)"
        }
        writePluginFiles()
    }

    func stop() {
        server.stop()
    }

    // MARK: Events

    /// `now` is the event's time. Snapshot mode passes times in the past, so its rows have different ages.
    func receive(_ id: UUID, _ envelope: Envelope, now: Date = Date()) {
        guard let agent = Agent(rawValue: envelope.agent),
              let decoded = agent.decode(envelope, requestID: id) else {
            server.reply(id, Decision(.passthrough))   // never leave a hook waiting on something we cannot show
            return
        }
        let key = Session.key(agent: agent, sessionID: decoded.sessionID)
        let current = sessions.first { $0.id == key }
        lastEventAt[agent] = now
        guard let session = Session.reduce(current, decoded, agent: agent, pid: envelope.pid,
                                           terminal: envelope.terminal, now: now) else {
            remove(key)
            return
        }
        put(session)
        switch decoded.event {
        case .permissionRequested:
            requestOwner[id] = key
            announce(key, request: id)   // needs the user: open and stay open
        case .inputNeeded where session.needsUser:
            announce(key)
        // A turn that ended while subagents worked finishes when the last of them stops. Until then the row
        // is running, so the note for the turn's own end does not show.
        case .turnEnded where !decoded.isSubagent, .turnFailed where !decoded.isSubagent,
             .subagentStopped where current?.subagents == 1 && session.base == .done:
            announce(key)
            scheduleArchive(session)
        default:
            break
        }
        watch(session)
    }

    /// A permission connection closed: answered here, answered in the terminal, cancelled, or the hook died.
    private func resolve(_ id: UUID) {
        guard let key = requestOwner.removeValue(forKey: id),
              var session = sessions.first(where: { $0.id == key }) else { return }
        session.resolvePermission(id: id)
        put(session)
        collapseIfIdle()
    }

    func answer(_ id: UUID, _ decision: Decision) {
        // Only an answer to a question carries an input.
        if decision.updatedInput != nil, let key = requestOwner[id], var session = sessions.first(where: { $0.id == key }) {
            session.questionAnswered()
            put(session)
        }
        server.reply(id, decision)   // the close that follows calls resolve
    }

    private func put(_ session: Session) {
        var all = sessions.filter { $0.id != session.id }
        all.append(session)
        // Creation time breaks ties, so rows move only when their attention level changes.
        sessions = all.sorted { ($0.attentionRank, $0.createdAt) < ($1.attentionRank, $1.createdAt) }
    }

    private func remove(_ key: String) {
        guard let session = sessions.first(where: { $0.id == key }) else { return }
        for pending in session.pending {
            requestOwner[pending.id] = nil
            server.reply(pending.id, Decision(.passthrough))
        }
        watchers.removeValue(forKey: key)?.source.cancel()
        sessions.removeAll { $0.id == key }
        if peekID == key { peekID = nil }
        // A quiet row that leaves must not close an island the pointer is on.
        if session.needsUser || sessions.isEmpty { collapseIfIdle() }
    }

    /// The "×" on a finished or failed row. The agent session is untouched; its next event brings the row back.
    func dismiss(_ key: String) {
        if sessions.first(where: { $0.id == key })?.canDismiss == true { remove(key) }
    }

    /// Removes a finished row after `archiveDelay` unless the session did anything since.
    /// One delayed action per finished turn; nothing repeats and nothing is stored.
    private func scheduleArchive(_ session: Session) {
        guard archiveFinished, let stamp = session.finishedAt else { return }
        let key = session.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.archiveDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.archiveFinished,
                      self.sessions.first(where: { $0.id == key })?.canArchive(finishedAt: stamp) == true else { return }
                self.remove(key)
            }
        }
    }

    /// Ends the session when its agent process exits. A kernel event, not a poll.
    private func watch(_ session: Session) {
        guard let pid = session.pid, watchers[session.id]?.pid != pid else { return }
        watchers[session.id]?.source.cancel()
        let key = session.id
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.remove(key) } }
        source.resume()
        watchers[key] = (pid, source)
        if kill(pid, 0) != 0, errno == ESRCH { remove(key) }   // it exited before we could watch
    }

    // MARK: Island actions

    /// The view animates the change; see IslandRoot.
    private func setExpanded(_ value: Bool) {
        guard expanded != value else { return }
        if value { peekID = nil }
        expanded = value
    }

    func open() {
        if !sessions.isEmpty { setExpanded(true) }
    }

    /// Collapses unless something still needs the user.
    func collapseIfIdle() {
        if !sessions.contains(where: \.needsUser) { setExpanded(false) }
    }

    /// A click on the island's own header.
    func closeByClick() {
        hoverArmed = false
        collapseIfIdle()
    }

    /// The pointer entered or left the island. Short delays tell intent from a pointer passing through.
    func hoverChanged(_ inside: Bool) {
        hoverWork?.cancel()
        if !inside { hoverArmed = true }
        guard openOnHover, hoverArmed || !inside else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                if inside { self?.open() } else { self?.collapseIfIdle() }
            }
        }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.06 : 0.3), execute: work)
    }

    /// Opens the island for a session that needs the user, or shows the finished note, unless the user is
    /// already looking at that session's terminal. `request` is the permission request that caused this, if any.
    private func announce(_ key: String, request: UUID? = nil) {
        guard let session = sessions.first(where: { $0.id == key }) else { return }
        let terminal = session.terminal
        // Codex shows its own prompt only after the hook returns, so a card that is not seen, or not needed
        // because the terminal is in front of the user, would hold the agent. Such a request goes straight back.
        let handBack = session.agent.promptWaitsForHook ? request : nil
        if let handBack, !islandIsVisible() {
            answer(handBack, Decision(.passthrough))
            return
        }
        // The terminal is asked only when its app is in front and it can be asked; otherwise nothing is spent.
        guard quietWhenWatching, let bundleID = terminal.bundleID, let script = TerminalTarget.tabScripts[bundleID],
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID else {
            show(key)
            return
        }
        Task {
            if await !isWatching(terminal, frontTab: script.front) {
                show(key)
            } else if let handBack {
                answer(handBack, Decision(.passthrough))
            }
        }
    }

    /// Reads the session again: it may have changed while the terminal was asked.
    private func show(_ key: String) {
        guard let session = sessions.first(where: { $0.id == key }) else { return }
        if session.needsUser { setExpanded(true) } else if session.canDismiss { showPeek(key) }
    }

    /// True only when the terminal's front tab is certainly the session's. Any failure means "not looking",
    /// and the island then behaves as if this check did not exist.
    private func isWatching(_ terminal: TerminalInfo, frontTab script: [String]) async -> Bool {
        var ttys = [terminal.tty].compactMap { $0 }
        // Inside tmux the tab belongs to a tmux client, and the pane must be the one that client shows (tmux(1), FORMATS).
        if let pane = terminal.tmuxPane {
            guard TerminalTarget.isTmuxPane(pane), let socket = terminal.tmuxSocket, let tmux = locateTool("tmux") else { return false }
            let answer = await runTool(tmux, ["-S", socket, "display-message", "-p", "-t", pane,
                                              "#{pane_active} #{window_active_clients_list}"])
            ttys = answer.status == 0 ? TerminalTarget.tmuxClientsShowingPane(answer.output) : []
        }
        guard !ttys.isEmpty else { return false }
        let front = await runTool(osascript, TerminalTarget.osascriptArguments(script))
        if front.status != 0 { commandLog += "Front tab check failed: \(front.output)\n" }
        return front.status == 0 && TerminalTarget.isFrontTab(front.output, among: ttys)
    }

    /// One short note that a session finished. A single delayed dismissal, not a repeating timer.
    private func showPeek(_ key: String) {
        guard peekWhenFinished, !expanded else { return }
        peekWork?.cancel()
        peekID = key
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.peekID = nil }
        }
        peekWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// The name on a row's terminal tag: the file name of the installed app with this bundle identifier, as the
    /// workspace reports it ("Ghostty", "iTerm"). An app the workspace does not know is named after the last
    /// part of its identifier. Nil when the hook captured no identifier.
    func appName(_ bundleID: String?) -> String? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        if let known = appNames[bundleID] { return known }
        let last = bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        let name = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?
            .deletingPathExtension().lastPathComponent ?? last.prefix(1).uppercased() + last.dropFirst()
        appNames[bundleID] = name
        return name
    }

    /// Brings the session's terminal to the front, then its own tab and pane.
    /// Never opens a new window: an unknown terminal is a no-op.
    func jump(to session: Session) {
        let terminal = session.terminal
        let app = terminal.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        if let url = app?.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        Task { await focusTab(terminal, appIsRunning: app != nil) }
        collapseIfIdle()
    }

    /// Each step is skipped when its input is missing or malformed; the app is already in front by then.
    private func focusTab(_ terminal: TerminalInfo, appIsRunning: Bool) async {
        var tty = terminal.tty
        // Inside tmux: show the pane, then treat the tmux client's terminal as the tab to show.
        // `switch-client -t %pane` changes session, window and pane (tmux(1)); the two selects still apply with no client attached.
        if let pane = terminal.tmuxPane, TerminalTarget.isTmuxPane(pane),
           let socket = terminal.tmuxSocket, let tmux = locateTool("tmux") {
            let clients = await runTool(tmux, ["-S", socket, "list-clients", "-F", "#{client_activity} #{client_tty}"])
            let client = clients.status == 0 ? TerminalTarget.mostRecentTmuxClient(clients.output) : nil
            var command = ["-S", socket, "select-window", "-t", pane, ";", "select-pane", "-t", pane]
            if let client { command += [";", "switch-client", "-c", client, "-t", pane] }
            let result = await runTool(tmux, command)
            if result.status != 0 { commandLog += "tmux jump failed: \(result.output)\n" }
            tty = client
        }
        // The terminal shows the tab whose tty this is. The script is a constant from the terminal's own scripting
        // dictionary, and the tty travels as an argument. Addressing an app that is not running would launch it,
        // and a launch opens a window, so the script runs only for a running app.
        if appIsRunning, let bundleID = terminal.bundleID, let script = TerminalTarget.tabScripts[bundleID],
           let tty, TerminalTarget.isDevicePath(tty) {
            let result = await runTool(osascript, TerminalTarget.osascriptArguments(script.focus, tty: tty))
            if result.status != 0 { commandLog += "Tab jump failed for \(tty) in \(bundleID): \(result.output)\n" }
        }
    }

    // MARK: Keyboard shortcuts

    /// Works out which request a shortcut would answer, and registers the key combinations only while there is one.
    private func syncShortcuts() {
        let pending = approveByKeyboard && expanded ? sessions.flatMap(\.pending).map(\.id) : []
        var target = ShortcutTarget.next(after: shortcutTarget, pending: pending, now: Date())
        if !hotkeys.setActive(target != nil) { target = nil }   // not registered: no card may show the combinations
        if shortcutTarget != target { shortcutTarget = target }
    }

    /// A key combination was pressed. It answers the marked card only, only while the island is open and on
    /// screen, and not in that card's first second as the target. A combination that means nothing for that
    /// card (allow on a question, a number on an approval) does nothing.
    private func shortcut(_ key: ShortcutKey) {
        guard approveByKeyboard, expanded, islandIsVisible(),
              let target = shortcutTarget, target.isArmed(at: Date()),
              let request = sessions.flatMap(\.pending).first(where: { $0.id == target.id })?.request,
              let decision = request.decision(for: key) else { return }
        answer(target.id, decision)
    }

    // MARK: Plugin and Doctor

    private func writePluginFiles() {
        guard let bundledHook else { return }
        for agent in Agent.allCases {
            do {
                try agent.writePlugin(marketplace: Paths.marketplace(for: agent), hookBinary: bundledHook, version: AppVersion.current.description)
            } catch {
                commandLog += "Could not write the \(agent.displayName) plugin files: \(error.localizedDescription)\n"
            }
        }
    }

    func refreshDoctor() async {
        var result = Doctor(bridgeError: doctor.bridgeError)
        for agent in Agent.allCases {
            var report = Doctor.AgentReport()
            let cli = agent.locateCLI()
            report.cliPath = cli?.path
            let hook = agent.hookBinary(in: Paths.marketplace(for: agent))
            if let bundledHook {
                report.hookCurrent = FileManager.default.contentsEqual(atPath: bundledHook.path, andPath: hook.path)
            }
            switch agent {
            case .claude, .codex:
                if let cli {
                    let listing = await runTool(cli, agent.listCommand)
                    report.pluginInstalled = listing.status == 0 && agent.pluginIsInstalled(listOutput: listing.output)
                }
            case .cursor:
                // The user's file is read and compared, nothing more. Skerry never writes it.
                let folder = CursorHooks.userFile.deletingLastPathComponent().path
                report.cliPath = FileManager.default.fileExists(atPath: folder) ? folder : nil
                report.missingEvents = CursorHooks.missingEvents(in: try? Data(contentsOf: CursorHooks.userFile), hook: hook)
                report.pluginInstalled = report.missingEvents.isEmpty
            case .opencode:
                // Installed means the file is there and is what this version writes; otherwise Install writes it again.
                report.pluginInstalled = (try? String(contentsOf: OpenCodePlugin.file, encoding: .utf8)) == OpenCodePlugin.source(hook: hook)
            }
            result.agents[agent] = report
        }
        doctor = result
    }

    /// Runs only from an Install button. Skerry never installs or reinstalls on its own.
    func install(_ agent: Agent) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        writePluginFiles()
        let hook = agent.hookBinary(in: Paths.marketplace(for: agent))
        switch agent {
        case .claude, .codex:
            guard let cli = agent.locateCLI() else { return }
            for command in agent.installCommands(marketplace: Paths.marketplace(for: agent)) {
                await runLogged(cli, command)
            }
        case .cursor:
            // Cursor's hooks live in the user's own file. Skerry hands over the lines and writes nothing.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(CursorHooks.snippet(hook: hook), forType: .string)
            commandLog += "Copied the Cursor hook lines. Add them to \(CursorHooks.userFile.path) yourself, then click Check again.\n"
        case .opencode:
            do {
                try OpenCodePlugin.write(to: OpenCodePlugin.file, hook: hook)
                commandLog += "Wrote \(OpenCodePlugin.file.path)\n"
            } catch {
                commandLog += "Could not write \(OpenCodePlugin.file.path): \(error.localizedDescription)\n"
            }
        }
        await refreshDoctor()
    }

    func removeEverything() async {
        guard !busy else { return }
        busy = true
        for agent in Agent.allCases {
            switch agent {
            case .claude, .codex:
                guard let cli = agent.locateCLI() else { continue }
                for command in agent.removeCommands { await runLogged(cli, command) }
            // The user's hooks file is not Skerry's to change; the confirmation asks the user to delete the lines.
            case .cursor: break
            // Skerry's own file, and nothing else in OpenCode's folder.
            case .opencode: try? FileManager.default.removeItem(at: OpenCodePlugin.file)
            }
        }
        server.stop()
        try? FileManager.default.removeItem(at: Paths.support)
        NSApp.terminate(nil)
    }

    // MARK: Updates

    /// Runs only from the "Check for updates" button: one request, no retry, and nothing is downloaded or installed.
    /// A failure shows next to the button and nowhere else.
    func checkForUpdates() async {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        defer { checkingForUpdates = false }
        var request = URLRequest(url: UpdateCheck.latestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        for (name, value) in UpdateCheck.headers { request.setValue(value, forHTTPHeaderField: name) }
        // Ephemeral: no cookies and no cache are kept on disk.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (body, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else {
            updateOutcome = .failed
            return
        }
        updateOutcome = UpdateCheck.outcome(status: status, body: body)
    }

    private func runLogged(_ cli: URL, _ arguments: [String]) async {
        let result = await runTool(cli, arguments)
        commandLog += "$ \(cli.lastPathComponent) \(arguments.joined(separator: " "))\n\(result.output)"
        if !result.output.hasSuffix("\n") { commandLog += "\n" }
        if result.status != 0 { commandLog += "exit \(result.status)\n" }
    }
}

extension Agent {
    /// The agent's command-line tool, from its fixed install locations.
    func locateCLI() -> URL? {
        cliSearchPaths.map { ($0 as NSString).expandingTildeInPath }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}

let osascript = URL(fileURLWithPath: "/usr/bin/osascript")

/// Finds a command-line tool in the usual install folders. A GUI app has no shell PATH to consult.
func locateTool(_ name: String) -> URL? {
    ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].map { "\($0)/\(name)" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { URL(fileURLWithPath: $0) }
}

/// Runs a tool with an argument list (no shell) and returns its exit status and combined output.
func runTool(_ executable: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            // An npm install of an agent's CLI needs node, which a GUI app's PATH does not include.
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "\(executable.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.resume(returning: (-1, error.localizedDescription))
                return
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()   // before waiting, so a full pipe cannot deadlock
            process.waitUntilExit()
            continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
        }
    }
}

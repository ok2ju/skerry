import AppKit
import Observation
import SkerryCore

struct Doctor: Equatable {
    var bridgeError: String?
    var claudePath: String?
    var hookCurrent = false
    var pluginInstalled = false
}

/// Owns every session. State changes only here, and only from a hook event, a closed connection, or a process exit.
@MainActor @Observable
final class AppModel {
    private(set) var sessions: [Session] = []
    private(set) var expanded = false
    /// A session that just finished, shown for a few seconds under the collapsed island.
    private(set) var peekID: String?
    var metrics = IslandMetrics()

    var openOnHover = UserDefaults.standard.object(forKey: "openOnHover") as? Bool ?? true {
        didSet { UserDefaults.standard.set(openOnHover, forKey: "openOnHover") }
    }
    var peekWhenFinished = UserDefaults.standard.object(forKey: "peekWhenFinished") as? Bool ?? true {
        didSet { UserDefaults.standard.set(peekWhenFinished, forKey: "peekWhenFinished") }
    }

    @ObservationIgnored private var hoverWork: DispatchWorkItem?
    @ObservationIgnored private var peekWork: DispatchWorkItem?
    /// False after a click closed the island under the pointer, until the pointer leaves; otherwise it would reopen at once.
    @ObservationIgnored private var hoverArmed = true
    private(set) var doctor = Doctor()
    private(set) var busy = false
    private(set) var commandLog = ""
    private(set) var lastEventAt: Date?

    @ObservationIgnored private let server = BridgeServer(socketPath: Paths.socketPath)
    /// Which session each open permission request belongs to.
    @ObservationIgnored private var requestOwner: [UUID: String] = [:]
    @ObservationIgnored private var watchers: [String: (pid: Int32, source: DispatchSourceProcess)] = [:]

    private var bundledHook: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "skerry-hook")
    }

    // MARK: Lifecycle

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

    func receive(_ id: UUID, _ envelope: Envelope) {
        guard envelope.agent == "claude",
              let decoded = ClaudePayload.decode(envelope.payload, requestID: id) else {
            server.reply(id, Decision(.passthrough))   // never leave a hook waiting on something we cannot show
            return
        }
        let key = Session.key(agent: envelope.agent, sessionID: decoded.sessionID)
        let current = sessions.first { $0.id == key }
        lastEventAt = Date()
        guard let session = Session.reduce(current, decoded, agent: envelope.agent, pid: envelope.pid,
                                           terminal: envelope.terminal, now: Date()) else {
            remove(key)
            return
        }
        put(session)
        switch decoded.event {
        case .permissionRequested:
            requestOwner[id] = key
            setExpanded(true)   // needs the user: open and stay open
        case .inputNeeded where session.needsUser:
            setExpanded(true)
        case .turnEnded where !decoded.isSubagent, .turnFailed where !decoded.isSubagent:
            showPeek(key)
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
        collapseIfIdle()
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

    /// Brings the session's terminal to the front, then its own tab and pane.
    /// Never opens a new window: an unknown terminal is a no-op.
    func jump(to session: Session) {
        let terminal = session.terminal
        if let bundleID = terminal.bundleID,
           let url = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        Task { await focusTab(terminal) }
        collapseIfIdle()
    }

    /// Each step is skipped when its input is missing or malformed; the app is already in front by then.
    private func focusTab(_ terminal: TerminalInfo) async {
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
        // Ghostty's scripting dictionary has `focus` for a terminal and a `tty` property on it (Ghostty.sdef, 1.4.0).
        // The tty travels as an argument, never inside the script text.
        if terminal.bundleID == "com.mitchellh.ghostty", let tty, TerminalTarget.isDevicePath(tty) {
            let result = await runTool(URL(fileURLWithPath: "/usr/bin/osascript"), [
                "-e", "on run argv",
                "-e", "with timeout of 3 seconds",
                "-e", "tell application id \"com.mitchellh.ghostty\" to focus (first terminal whose tty is (item 1 of argv))",
                "-e", "end timeout",
                "-e", "end run",
                tty,
            ])
            if result.status != 0 { commandLog += "Ghostty tab jump failed for \(tty): \(result.output)\n" }
        }
    }

    // MARK: Plugin and Doctor

    private func writePluginFiles() {
        guard let bundledHook else { return }
        do {
            try ClaudePlugin.write(marketplace: Paths.marketplace, hookBinary: bundledHook, version: "0.1.0")
        } catch {
            commandLog += "Could not write plugin files: \(error.localizedDescription)\n"
        }
    }

    func refreshDoctor() async {
        var result = Doctor(bridgeError: doctor.bridgeError)
        let cli = ClaudeCLI.locate()
        result.claudePath = cli?.path
        if let bundledHook {
            result.hookCurrent = FileManager.default.contentsEqual(
                atPath: bundledHook.path, andPath: ClaudePlugin.hookBinary(in: Paths.marketplace).path)
        }
        if let cli {
            let listing = await runTool(cli, ["plugin", "list", "--json"])
            result.pluginInstalled = listing.status == 0 && listing.output.contains(ClaudePlugin.installID)
        }
        doctor = result
    }

    /// Runs only from the Install button. Skerry never installs or reinstalls on its own.
    func install() async {
        guard let cli = ClaudeCLI.locate(), !busy else { return }
        busy = true
        defer { busy = false }
        writePluginFiles()
        await runLogged(cli, ["plugin", "marketplace", "add", Paths.marketplace.path])
        await runLogged(cli, ["plugin", "install", ClaudePlugin.installID, "--scope", "user"])
        await refreshDoctor()
    }

    func removeEverything() async {
        guard !busy else { return }
        busy = true
        if let cli = ClaudeCLI.locate() {
            await runLogged(cli, ["plugin", "uninstall", ClaudePlugin.installID])
            await runLogged(cli, ["plugin", "marketplace", "remove", ClaudePlugin.name])
        }
        server.stop()
        try? FileManager.default.removeItem(at: Paths.support)
        NSApp.terminate(nil)
    }

    private func runLogged(_ cli: URL, _ arguments: [String]) async {
        let result = await runTool(cli, arguments)
        commandLog += "$ claude \(arguments.joined(separator: " "))\n\(result.output)"
        if !result.output.hasSuffix("\n") { commandLog += "\n" }
        if result.status != 0 { commandLog += "exit \(result.status)\n" }
    }
}

enum ClaudeCLI {
    /// Fixed install locations only. The user's shell profile is never sourced.
    static let searchPaths = ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]

    static func locate() -> URL? {
        searchPaths.map { ($0 as NSString).expandingTildeInPath }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }
}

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
            // An npm install of Claude Code needs node, which a GUI app's PATH does not include.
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

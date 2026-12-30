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
    var expanded = false
    var metrics = IslandMetrics()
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

    private func receive(_ id: UUID, _ envelope: Envelope) {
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
        switch decoded.event {
        case .permissionRequested:
            requestOwner[id] = key
            expanded = true   // needs the user: open and stay open
        case .inputNeeded where session.needsUser:
            expanded = true
        default:
            break
        }
        put(session)
        watch(session)
    }

    /// A permission connection closed: answered here, answered in the terminal, cancelled, or the hook died.
    private func resolve(_ id: UUID) {
        guard let key = requestOwner.removeValue(forKey: id),
              var session = sessions.first(where: { $0.id == key }) else { return }
        session.resolvePermission(id: id)
        put(session)
        if !sessions.contains(where: \.needsUser) { expanded = false }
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
        if !sessions.contains(where: \.needsUser) { expanded = false }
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

    /// Collapses unless something still needs the user.
    func collapseIfIdle() {
        if !sessions.contains(where: \.needsUser) { expanded = false }
    }

    /// Brings the app that hosts the session to the front. Never opens a new window: an unknown terminal is a no-op.
    func jump(to session: Session) {
        guard let bundleID = session.terminal.bundleID,
              let url = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        collapseIfIdle()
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
            let listing = await ClaudeCLI.run(cli, ["plugin", "list", "--json"])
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
        let result = await ClaudeCLI.run(cli, arguments)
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

    static func run(_ executable: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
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
}

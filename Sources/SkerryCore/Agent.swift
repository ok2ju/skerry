import Foundation

/// The agents Skerry serves. The raw value is the first argument of `skerry-hook` and the envelope's `agent`.
///
/// Everything that differs between agents is a `switch` over this type, so adding a case makes the compiler
/// name each place that needs an answer. An agent also needs its own payload decoder and its own plugin
/// or hook lines (see Claude.swift, Codex.swift, Cursor.swift, and OpenCode.swift). The session reducer is shared and knows nothing about agents.
public enum Agent: String, CaseIterable, Sendable {
    case claude
    case codex
    case cursor
    case opencode

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        // The vendor's pages now say "Grok Build"; the hooks file, its variables, and this milestone say Cursor.
        case .cursor: return "Cursor"
        case .opencode: return "OpenCode"
        }
    }

    /// The short name on a row's tag.
    public var tag: String {
        switch self {
        case .claude: return "Claude"
        case .codex, .cursor, .opencode: return displayName
        }
    }

    /// Reduces a raw hook payload to what the session state needs. Nil for a payload Skerry does not show.
    public func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        switch self {
        case .claude: return ClaudePayload.decode(payload, requestID: requestID)
        case .codex: return CodexPayload.decode(payload, requestID: requestID)
        case .cursor: return CursorPayload.decode(payload)
        case .opencode: return OpenCodePayload.decode(payload, requestID: requestID)
        }
    }

    /// Decodes what a hook sent. A hook that speaks a version before 2 is an older copy that drops
    /// `updatedInput` and would print a plain allow, which lets a question tool run without an answer. Through
    /// such a hook no answer may be sent: the question is shown, and answered in the terminal.
    public func decode(_ envelope: Envelope, requestID: UUID) -> DecodedEvent? {
        guard var decoded = decode(envelope.payload, requestID: requestID) else { return nil }
        if envelope.v < Envelope.currentVersion, case .permissionRequested(let id, var request) = decoded.event {
            request.input = nil
            decoded.event = .permissionRequested(id: id, request)
        }
        return decoded
    }

    /// Whether the hook waits for the app's decision on this payload.
    public func wantsDecision(_ payload: JSONValue) -> Bool {
        switch self {
        // Claude Code and Codex both name the event that can be answered "PermissionRequest".
        case .claude, .codex: return payload["hook_event_name"]?.string == "PermissionRequest"
        // Cursor documents no event for its own permission prompt, so nothing is ever answered.
        case .cursor: return false
        case .opencode: return payload["type"]?.string == OpenCodePlugin.permissionType
        }
    }

    /// What the hook prints for a permission decision. Nil means print nothing, which leaves the agent's own prompt in charge.
    public func permissionOutput(_ decision: Decision) -> Data? {
        switch self {
        // Codex documents the same PermissionRequest output as Claude Code (https://learn.chatgpt.com/docs/hooks).
        case .claude, .codex: return ClaudeOutput.permission(decision)
        case .cursor: return nil
        // Read by Skerry's own plugin, which sets the documented `effect` of the evaluate hook.
        case .opencode: return OpenCodePlugin.answer(decision)
        }
    }

    /// What the hook prints when it has no decision to print. Nil means print nothing.
    public func plainOutput(_ payload: JSONValue) -> Data? {
        switch self {
        case .claude, .codex, .opencode: return nil
        // Cursor uses a hook's JSON output and counts "no output" as a failed hook.
        case .cursor: return CursorHooks.output(payload)
        }
    }

    /// True when the agent shows its own permission prompt only after the hook has returned.
    /// A card for such an agent holds the agent, so the app hands a request back when the card would not be seen.
    public var promptWaitsForHook: Bool {
        switch self {
        case .claude: return false   // the terminal prompt stays visible next to the card
        case .codex: return true     // "runs when Codex is about to ask for approval"; Codex waits for the hook
        case .cursor: return false   // never asks through Skerry
        case .opencode: return true  // the evaluate hook runs "before ... a permission prompt is published"
        }
    }

    /// Whether an executable among the hook's ancestors is the agent itself.
    /// The app ends a session when that process exits, so the rule must not match a bystander.
    public func isAgentExecutable(_ path: String) -> Bool {
        switch self {
        // Native installs run a binary under a "claude" folder; npm installs run node.
        case .claude: return path.lowercased().contains("claude") || path.hasSuffix("/node")
        // The documentation does not name the process, so only a file name that starts with "codex" counts.
        case .codex: return (path as NSString).lastPathComponent.lowercased().hasPrefix("codex")
        // Hooks are started by a desktop app whose processes the documentation does not name, and a helper
        // process can end while its sessions go on. No process is watched.
        case .cursor: return false
        // The plugin runs inside OpenCode's server; when that exits, its sessions are over.
        case .opencode: return (path as NSString).lastPathComponent.lowercased().hasPrefix("opencode")
        }
    }

    /// What the hook reports about where the session runs.
    /// A Claude Code or Codex hook runs in the session's own terminal. A Cursor hook is started by the desktop app,
    /// and the OpenCode plugin by a server that every terminal shares, so a tty or tmux pane found there would
    /// point at some other tab. For those two only the owning app is reported.
    public func terminal(environment: [String: String], tty: String?) -> TerminalInfo {
        switch self {
        case .claude, .codex: return TerminalInfo(environment: environment, tty: tty)
        case .cursor, .opencode: return TerminalInfo(bundleID: environment["__CFBundleIdentifier"])
        }
    }

    /// Fixed install locations of the agent's command-line tool. The user's shell profile is never sourced.
    public var cliSearchPaths: [String] {
        switch self {
        case .claude: return ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        case .codex: return ["~/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        // Nothing is run for Cursor, so no tool is looked for.
        case .cursor: return []
        // Doctor only reports it; installing writes a file and runs nothing.
        case .opencode: return ["~/.opencode/bin/opencode", "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"]
        }
    }

    /// The agent's folder under Skerry's support directory: a local marketplace for Claude Code and Codex,
    /// and only the hook binary for Cursor and OpenCode.
    public var marketplaceFolder: String {
        switch self {
        case .claude: return "marketplace"
        case .codex: return "codex-marketplace"
        case .cursor: return "cursor"
        case .opencode: return "opencode"
        }
    }

    /// The JSON files of the agent's marketplace and plugin, by path inside the marketplace folder.
    func pluginFiles(version: String) -> [String: [String: Any]] {
        switch self {
        case .claude: return ClaudePlugin.files(version: version)
        case .codex: return CodexPlugin.files(version: version)
        // Cursor's lines live in the user's hooks file and OpenCode's plugin in OpenCode's folder; neither is written here.
        case .cursor, .opencode: return [:]
        }
    }

    /// Writes the agent's marketplace, its plugin, and a copy of the hook binary. Safe to repeat.
    public func writePlugin(marketplace: URL, hookBinary source: URL, version: String) throws {
        for (path, object) in pluginFiles(version: version) {
            try PluginFiles.writeJSON(object, to: marketplace.appending(path: path))
        }
        try PluginFiles.installHook(from: source, to: hookBinary(in: marketplace))
    }

    /// The agent's copy of the hook binary.
    public func hookBinary(in marketplace: URL) -> URL {
        switch self {
        case .claude, .codex: return marketplace.appending(path: "plugins/\(pluginName)/bin/skerry-hook")
        case .cursor, .opencode: return marketplace.appending(path: "bin/skerry-hook")
        }
    }

    /// Arguments for the agent's own CLI, one list per command, in order. Nothing else installs the plugin.
    public func installCommands(marketplace: URL) -> [[String]] {
        switch self {
        case .claude: return [["plugin", "marketplace", "add", marketplace.path],
                              ["plugin", "install", pluginInstallID, "--scope", "user"]]
        case .codex: return [["plugin", "marketplace", "add", marketplace.path],
                             ["plugin", "add", pluginInstallID]]
        // No command installs these two: see CursorHooks and OpenCodePlugin.
        case .cursor, .opencode: return []
        }
    }

    public var removeCommands: [[String]] {
        switch self {
        case .claude: return [["plugin", "uninstall", pluginInstallID], ["plugin", "marketplace", "remove", pluginName]]
        case .codex: return [["plugin", "remove", pluginInstallID], ["plugin", "marketplace", "remove", pluginName]]
        case .cursor, .opencode: return []
        }
    }

    /// Lists the installed plugins as JSON; `pluginIsInstalled` reads the answer.
    public var listCommand: [String] { ["plugin", "list", "--json"] }

    /// Whether the answer of `listCommand` shows Skerry's plugin.
    public func pluginIsInstalled(listOutput: String) -> Bool {
        switch self {
        // The format of `claude plugin list --json` is not documented; the install id appears in it.
        case .claude: return listOutput.contains(pluginInstallID)
        case .codex: return CodexPlugin.isInstalled(listOutput: listOutput)
        // Not found by a command: Doctor reads the hooks file or the plugin file.
        case .cursor, .opencode: return false
        }
    }
}

/// Both plugins are called "skerry" in a marketplace called "skerry".
let pluginName = "skerry"
let pluginInstallID = "skerry@skerry"

/// File steps shared by the plugins Skerry generates.
enum PluginFiles {
    static func writeJSON(_ object: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            .write(to: url, options: .atomic)
    }

    /// Copies the hook binary when it differs and marks it executable.
    static func installHook(from source: URL, to installed: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.contentsEqual(atPath: source.path, andPath: installed.path) {
            if files.fileExists(atPath: installed.path) { try files.removeItem(at: installed) }
            try files.copyItem(at: source, to: installed)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
    }
}

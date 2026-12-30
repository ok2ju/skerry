import Foundation

/// The agents Skerry serves. The raw value is the first argument of `skerry-hook` and the envelope's `agent`.
///
/// Everything that differs between agents is a `switch` over this type, so adding a case makes the compiler
/// name each place that needs an answer. An agent also needs its own payload decoder and its own plugin
/// (see Claude.swift and Codex.swift). The session reducer is shared and knows nothing about agents.
public enum Agent: String, CaseIterable, Sendable {
    case claude
    case codex

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    /// Reduces a raw hook payload to what the session state needs. Nil for a payload Skerry does not show.
    public func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        switch self {
        case .claude: return ClaudePayload.decode(payload, requestID: requestID)
        case .codex: return CodexPayload.decode(payload, requestID: requestID)
        }
    }

    /// What the hook prints for a permission decision. Nil means print nothing, which leaves the agent's own prompt in charge.
    public func permissionOutput(_ decision: Decision) -> Data? {
        switch self {
        // Codex documents the same PermissionRequest output as Claude Code (https://learn.chatgpt.com/docs/hooks).
        case .claude, .codex: return ClaudeOutput.permission(decision)
        }
    }

    /// True when the agent shows its own permission prompt only after the hook has returned.
    /// A card for such an agent holds the agent, so the app hands a request back when the card would not be seen.
    public var promptWaitsForHook: Bool {
        switch self {
        case .claude: return false   // the terminal prompt stays visible next to the card
        case .codex: return true     // "runs when Codex is about to ask for approval"; Codex waits for the hook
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
        }
    }

    /// Fixed install locations of the agent's command-line tool. The user's shell profile is never sourced.
    public var cliSearchPaths: [String] {
        switch self {
        case .claude: return ["~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        case .codex: return ["~/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        }
    }

    /// The folder under Skerry's support directory that holds this agent's local marketplace.
    public var marketplaceFolder: String {
        switch self {
        case .claude: return "marketplace"
        case .codex: return "codex-marketplace"
        }
    }

    /// The JSON files of the agent's marketplace and plugin, by path inside the marketplace folder.
    func pluginFiles(version: String) -> [String: [String: Any]] {
        switch self {
        case .claude: return ClaudePlugin.files(version: version)
        case .codex: return CodexPlugin.files(version: version)
        }
    }

    /// Writes the agent's marketplace, its plugin, and a copy of the hook binary. Safe to repeat.
    public func writePlugin(marketplace: URL, hookBinary source: URL, version: String) throws {
        for (path, object) in pluginFiles(version: version) {
            try PluginFiles.writeJSON(object, to: marketplace.appending(path: path))
        }
        try PluginFiles.installHook(from: source, to: hookBinary(in: marketplace))
    }

    /// The copy of the hook binary inside the agent's plugin.
    public func hookBinary(in marketplace: URL) -> URL {
        marketplace.appending(path: "plugins/\(pluginName)/bin/skerry-hook")
    }

    /// Arguments for the agent's own CLI, one list per command, in order. Nothing else installs the plugin.
    public func installCommands(marketplace: URL) -> [[String]] {
        switch self {
        case .claude: return [["plugin", "marketplace", "add", marketplace.path],
                              ["plugin", "install", pluginInstallID, "--scope", "user"]]
        case .codex: return [["plugin", "marketplace", "add", marketplace.path],
                             ["plugin", "add", pluginInstallID]]
        }
    }

    public var removeCommands: [[String]] {
        switch self {
        case .claude: return [["plugin", "uninstall", pluginInstallID], ["plugin", "marketplace", "remove", pluginName]]
        case .codex: return [["plugin", "remove", pluginInstallID], ["plugin", "marketplace", "remove", pluginName]]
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

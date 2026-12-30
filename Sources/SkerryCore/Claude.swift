import Foundation

/// Claude Code hook payloads. Reference: https://code.claude.com/docs/en/hooks
public enum ClaudePayload {
    public static func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        guard let name = payload["hook_event_name"]?.string,
              let sessionID = payload["session_id"]?.string else { return nil }

        let event: SessionEvent
        switch name {
        case "SessionStart": event = .sessionStart
        case "UserPromptSubmit": event = .promptSubmitted(payload["prompt"]?.string.map(clip))
        case "PermissionRequest":
            event = .permissionRequested(id: requestID, toolRequest(payload))
        // Only input-needed notification types are registered (see ClaudePlugin), so any that arrives counts.
        case "Notification": event = .inputNeeded(payload["message"]?.string)
        case "Stop": event = .turnEnded(payload["last_assistant_message"]?.string.map(clip))
        case "StopFailure": event = .turnFailed
        case "Interrupt": event = .interrupted
        case "SubagentStart": event = .subagentStarted
        case "SubagentStop": event = .subagentStopped
        case "SessionEnd": event = .sessionEnded
        default: return nil
        }
        return DecodedEvent(sessionID: sessionID,
                            cwd: payload["cwd"]?.string,
                            title: payload["session_title"]?.string,
                            isSubagent: payload["agent_id"]?.string != nil,
                            event: event)
    }

    /// Text kept for display only. A written file can be megabytes; the card shows its start.
    private static func clip(_ text: String) -> String {
        text.count > 4000 ? String(text.prefix(4000)) + "\n…" : text
    }

    private static func toolRequest(_ payload: JSONValue) -> ToolRequest {
        let tool = payload["tool_name"]?.string ?? "Tool"
        let input = payload["tool_input"] ?? .null
        let path = input["file_path"]?.string
        var request = ToolRequest(toolName: tool,
                                  detail: input["command"]?.string ?? path ?? input.prettyPrinted,
                                  agentType: payload["agent_type"]?.string)
        switch tool {
        case "Bash":
            request.title = "Run command"
            request.note = input["description"]?.string
        case "Edit":
            request.title = "Edit file"
            request.removed = input["old_string"]?.string.map(clip)
            request.added = input["new_string"]?.string.map(clip)
        case "Write":
            request.title = "Write file"
            request.added = input["content"]?.string.map(clip)
        case "Read":
            request.title = "Read file"
        case "WebFetch":
            request.title = "Fetch page"
            request.detail = input["url"]?.string ?? request.detail
        case "WebSearch":
            request.title = "Search the web"
            request.detail = input["query"]?.string ?? request.detail
        default:
            break
        }
        return request
    }
}

public enum ClaudeOutput {
    /// What the hook prints for a PermissionRequest. Nil means print nothing, which leaves Claude Code's own prompt in charge.
    public static func permission(_ decision: Decision) -> Data? {
        let body: [String: Any]
        switch decision.decision {
        case .passthrough: return nil
        case .allow: body = ["behavior": "allow"]
        case .deny: body = ["behavior": "deny", "message": decision.message ?? "Denied from Skerry"]
        }
        let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": body]]
        return try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
    }
}

/// The Claude Code plugin Skerry ships: a local directory marketplace holding one plugin.
/// Hooks live here, never in the user's settings.json.
public enum ClaudePlugin {
    public static let name = "skerry"
    public static let installID = "skerry@skerry"

    /// Fire-and-forget events. PreToolUse and PostToolUse are left out on purpose: one process per tool call is too much for a display detail.
    public static let asyncEvents = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "StopFailure",
                                     "Interrupt", "SubagentStart", "SubagentStop", "SessionEnd"]
    /// Long, so the card can wait for the user. A cancelled hook closes its socket and the card goes away.
    public static let permissionTimeoutSeconds = 86_400
    static let notificationMatcher = "elicitation_dialog|agent_needs_input"
    static let command = "\"${CLAUDE_PLUGIN_ROOT}/bin/skerry-hook\" claude"

    public static func pluginDirectory(in marketplace: URL) -> URL {
        marketplace.appending(path: "plugins/\(name)")
    }

    public static func hookBinary(in marketplace: URL) -> URL {
        pluginDirectory(in: marketplace).appending(path: "bin/skerry-hook")
    }

    static func hooksDocument() -> [String: Any] {
        var events: [String: Any] = [:]
        for event in asyncEvents {
            var group: [String: Any] = ["hooks": [["type": "command", "command": command, "async": true]]]
            if event == "Notification" { group["matcher"] = notificationMatcher }
            events[event] = [group]
        }
        events["PermissionRequest"] = [["hooks": [["type": "command", "command": command,
                                                   "timeout": permissionTimeoutSeconds]]]]
        return ["hooks": events]
    }

    /// Writes the marketplace, the plugin, and a copy of the hook binary. Safe to repeat.
    public static func write(marketplace: URL, hookBinary source: URL, version: String) throws {
        let files = FileManager.default
        let plugin = pluginDirectory(in: marketplace)
        let installed = hookBinary(in: marketplace)
        for directory in [marketplace.appending(path: ".claude-plugin"), plugin.appending(path: ".claude-plugin"),
                          plugin.appending(path: "hooks"), installed.deletingLastPathComponent()] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try json(["name": name, "owner": ["name": "Skerry"],
                  "plugins": [["name": name, "source": "./plugins/\(name)",
                               "description": "Reports Claude Code session events to the Skerry app."]]])
            .write(to: marketplace.appending(path: ".claude-plugin/marketplace.json"), options: .atomic)
        try json(["name": name, "version": version,
                  "description": "Reports Claude Code session events to the Skerry app."])
            .write(to: plugin.appending(path: ".claude-plugin/plugin.json"), options: .atomic)
        try json(hooksDocument()).write(to: plugin.appending(path: "hooks/hooks.json"), options: .atomic)

        if !files.contentsEqual(atPath: source.path, andPath: installed.path) {
            if files.fileExists(atPath: installed.path) { try files.removeItem(at: installed) }
            try files.copyItem(at: source, to: installed)
        }
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
    }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}

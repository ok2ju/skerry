import Foundation

/// Claude Code hook payloads. Reference: https://code.claude.com/docs/en/hooks
public enum ClaudePayload {
    public static func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        guard let name = payload["hook_event_name"]?.string,
              let sessionID = payload["session_id"]?.string else { return nil }

        let event: SessionEvent
        switch name {
        case "SessionStart": event = .sessionStart
        case "UserPromptSubmit": event = .promptSubmitted(payload["prompt"]?.string.map(clipForDisplay))
        case "PermissionRequest":
            event = .permissionRequested(id: requestID, toolRequest(payload))
        // Only input-needed notification types are registered (see ClaudePlugin), so any that arrives counts.
        case "Notification": event = .inputNeeded(payload["message"]?.string)
        case "Stop": event = .turnEnded(payload["last_assistant_message"]?.string.map(clipForDisplay))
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

    private static func toolRequest(_ payload: JSONValue) -> ToolRequest {
        let tool = payload["tool_name"]?.string ?? "Tool"
        let input = payload["tool_input"] ?? .null
        // The input fields that get a place of their own on the card. Every other field goes to `otherInput`.
        var shown: Set<String> = []
        func take(_ key: String) -> String? {
            guard let text = input[key]?.string else { return nil }
            shown.insert(key)
            return text
        }
        var request = ToolRequest(toolName: tool, detail: "", agentType: payload["agent_type"]?.string)
        var detail: String?
        switch tool {
        case "Bash":
            request.title = "Run command"
            request.note = take("description")
        case "Edit":
            request.title = "Edit file"
            request.removed = take("old_string").map(clipForDisplay)
            request.added = take("new_string").map(clipForDisplay)
        case "Write":
            request.title = "Write file"
            request.added = take("content").map(clipForDisplay)
        case "Read":
            request.title = "Read file"
        case "WebFetch":
            request.title = "Fetch page"
            detail = take("url")
        case "WebSearch":
            request.title = "Search the web"
            detail = take("query")
        default:
            break
        }
        if let detail = detail ?? take("command") ?? take("file_path") {
            request.detail = detail
            request.otherInput = unshownFields(of: input, shown: shown)
        } else {
            request.detail = input.prettyPrinted   // the whole input, so no field is left over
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
    /// Fire-and-forget events. PreToolUse and PostToolUse are left out on purpose: one process per tool call is too much for a display detail.
    public static let asyncEvents = ["SessionStart", "UserPromptSubmit", "Notification", "Stop", "StopFailure",
                                     "Interrupt", "SubagentStart", "SubagentStop", "SessionEnd"]
    /// Long, so the card can wait for the user. A cancelled hook closes its socket and the card goes away.
    public static let permissionTimeoutSeconds = 86_400
    static let notificationMatcher = "elicitation_dialog|agent_needs_input"
    static let command = "\"${CLAUDE_PLUGIN_ROOT}/bin/skerry-hook\" claude"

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

    /// The JSON files of the marketplace and its plugin, by path inside the marketplace folder.
    static func files(version: String) -> [String: [String: Any]] {
        let plugin = "plugins/\(pluginName)"
        let description = "Reports Claude Code session events to the Skerry app."
        return [
            ".claude-plugin/marketplace.json": ["name": pluginName, "owner": ["name": "Skerry"],
                                                "plugins": [["name": pluginName, "source": "./\(plugin)",
                                                             "description": description]]],
            "\(plugin)/.claude-plugin/plugin.json": ["name": pluginName, "version": version, "description": description],
            "\(plugin)/hooks/hooks.json": hooksDocument(),
        ]
    }
}

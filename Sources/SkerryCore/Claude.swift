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
            request.removed = input["old_string"]?.string.map(clipForDisplay)
            request.added = input["new_string"]?.string.map(clipForDisplay)
        case "Write":
            request.title = "Write file"
            request.added = input["content"]?.string.map(clipForDisplay)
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

import Foundation

/// Codex hook payloads. Reference: https://learn.chatgpt.com/docs/hooks (read 2026-12-30).
/// Written from the documentation; no payload was captured from a real Codex.
public enum CodexPayload {
    public static func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        guard let name = payload["hook_event_name"]?.string,
              let sessionID = payload["session_id"]?.string else { return nil }

        let event: SessionEvent
        switch name {
        // Also fires after compaction (source "compact"); the reducer makes only a new session idle.
        case "SessionStart": event = .sessionStart
        case "UserPromptSubmit": event = .promptSubmitted(payload["prompt"]?.string.map(clipForDisplay))
        case "PreToolUse":
            event = .toolStarted(ToolActivity.label(tool: payload["tool_name"]?.string ?? "Tool",
                                                    input: payload["tool_input"] ?? .null))
        case "PermissionRequest": event = .permissionRequested(id: requestID, toolRequest(payload))
        case "Stop": event = .turnEnded(payload["last_assistant_message"]?.string.map(clipForDisplay))
        case "Interrupt": event = .interrupted
        case "SubagentStart": event = .subagentStarted
        case "SubagentStop": event = .subagentStopped
        case "SessionEnd": event = .sessionEnded
        // Codex has no event for a failed turn and none for "needs input", so those states are never reached.
        default: return nil
        }
        // Codex sends no session title. Subagent hooks carry the parent's session id and an agent_id.
        return DecodedEvent(sessionID: sessionID,
                            cwd: payload["cwd"]?.string,
                            isSubagent: payload["agent_id"]?.string != nil,
                            event: event)
    }

    private static func toolRequest(_ payload: JSONValue) -> ToolRequest {
        let tool = payload["tool_name"]?.string ?? "Tool"
        let input = payload["tool_input"] ?? .null
        // "Bash and apply_patch use tool_input.command while MCP tools send all the arguments."
        let command = input["command"]?.string
        let note = input["description"]?.string
        var request = ToolRequest(toolName: tool,
                                  note: note,
                                  detail: command.map(clipForDisplay) ?? input.prettyPrinted,
                                  agentType: payload["agent_type"]?.string)
        // Without a command the whole input is the card's text already.
        if command != nil {
            request.otherInput = unshownFields(of: input, shown: note == nil ? ["command"] : ["command", "description"])
        }
        switch tool {
        case "Bash": request.title = "Run command"
        // The patch text is shown as sent: its format is not part of the hook documentation, so it is not parsed.
        case "apply_patch": request.title = "Edit files"
        default: break
        }
        return request
    }
}

/// The Codex plugin Skerry ships: a local marketplace root holding one plugin with bundled hooks.
/// Hooks live here, never in the user's hooks.json or config.toml.
/// Reference: https://developers.openai.com/plugins/build/plugins (read 2026-12-30).
public enum CodexPlugin {
    /// Background hooks: Codex does not wait for them. PreToolUse is here and PostToolUse is not, as for Claude Code.
    public static let asyncEvents = ["SessionStart", "UserPromptSubmit", "PreToolUse", "Stop", "Interrupt", "SubagentStart", "SubagentStop"]
    /// Shown by Codex while the permission hook waits, because Codex's own prompt appears only after the hook returns.
    static let permissionStatus = "Waiting for your answer in Skerry"
    /// Commands run through a shell; PLUGIN_ROOT is set by Codex to the installed plugin's folder.
    static let command = "\"${PLUGIN_ROOT}/bin/skerry-hook\" codex"

    static func hooksDocument() -> [String: Any] {
        var events: [String: Any] = [:]
        for event in asyncEvents {
            events[event] = [["hooks": [["type": "command", "command": command, "async": true]]]]
        }
        // No timeout: Codex's default (600 s) bounds how long an unanswered card can hold the agent.
        events["PermissionRequest"] = [["hooks": [["type": "command", "command": command,
                                                   "statusMessage": permissionStatus]]]]
        // Codex always runs SessionEnd synchronously, with a 1 s default; the hook is done well inside that.
        events["SessionEnd"] = [["hooks": [["type": "command", "command": command]]]]
        return ["hooks": events]
    }

    /// The JSON files of the marketplace and its plugin, by path inside the marketplace folder.
    static func files(version: String) -> [String: [String: Any]] {
        let plugin = "plugins/\(pluginName)"
        return [
            // "Always include policy.installation, policy.authentication, and category on each plugin entry."
            ".agents/plugins/marketplace.json": ["name": pluginName,
                                                 "interface": ["displayName": "Skerry"],
                                                 "plugins": [["name": pluginName,
                                                              "source": ["source": "local", "path": "./\(plugin)"],
                                                              "policy": ["installation": "AVAILABLE", "authentication": "ON_INSTALL"],
                                                              "category": "Productivity"]]],
            // No "hooks" entry: Codex finds hooks/hooks.json in the plugin root by default.
            "\(plugin)/.codex-plugin/plugin.json": ["name": pluginName, "version": version,
                                                    "description": "Reports Codex session events to the Skerry app."],
            "\(plugin)/hooks/hooks.json": hooksDocument(),
        ]
    }

    /// Reads the answer of `codex plugin list --json`: an `installed` array whose entries carry
    /// `name`, `marketplaceName`, and `enabled`. Anything that does not parse counts as not installed.
    static func isInstalled(listOutput: String) -> Bool {
        guard let listing = try? JSONDecoder().decode(JSONValue.self, from: Data(listOutput.utf8)),
              case .array(let installed)? = listing["installed"] else { return false }
        return installed.contains { entry in
            entry["name"]?.string == pluginName && entry["marketplaceName"]?.string == pluginName
                && entry["enabled"] != .bool(false)
        }
    }
}

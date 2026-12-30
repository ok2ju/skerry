import Foundation

/// Cursor hook payloads. Reference: https://docs.grok.com/build/agents-window/hooks, where cursor.com/docs now
/// redirects (read 2026-12-30). Written from the documentation; no payload was captured from a real Cursor.
public enum CursorPayload {
    public static func decode(_ payload: JSONValue) -> DecodedEvent? {
        // "session_id ... Unique identifier for this session (same as conversation_id)"; every hook carries conversation_id.
        guard let name = payload["hook_event_name"]?.string,
              let sessionID = payload["conversation_id"]?.string ?? payload["session_id"]?.string else { return nil }

        let event: SessionEvent
        switch name {
        case "sessionStart": event = .sessionStart
        case "beforeSubmitPrompt": event = .promptSubmitted(payload["prompt"]?.string.map(clipForDisplay))
        case "stop":
            // status is "completed", "aborted", or "error". The hook carries no last message.
            switch payload["status"]?.string {
            case "error": event = .turnFailed
            case "aborted": event = .interrupted
            default: event = .turnEnded(nil)
            }
        case "sessionEnd": event = .sessionEnded
        // Cursor has no event for its own permission prompt and none for "needs input", so those states are never reached.
        default: return nil
        }
        // Cursor sends no session title and no cwd outside the tool hooks; the first workspace root is the folder.
        var folder: String?
        if case .array(let roots)? = payload["workspace_roots"] { folder = roots.first?.string }
        return DecodedEvent(sessionID: sessionID, cwd: folder, event: event)
    }
}

/// The hook lines for Cursor. Cursor reads user hooks only from the user's own `~/.cursor/hooks.json`, and gives
/// no way to load a plugin from a local folder, so Skerry never writes these lines anywhere: it shows them for
/// the user to add, and reads the file to report whether they are there.
public enum CursorHooks {
    /// sessionStart and sessionEnd are fire-and-forget; beforeSubmitPrompt and stop are the start and end of a turn.
    /// Tool, shell, and subagent hooks are left out (docs/spec.md, 4.10).
    public static let events = ["sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd"]

    /// The user's hooks file. Read by Doctor, never written.
    public static var userFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".cursor/hooks.json")
    }

    /// "a shell string, an absolute path, or a relative path". The path holds a space, so it is quoted.
    public static func command(hook: URL) -> String { "\"\(hook.path)\" cursor" }

    /// A complete version 1 hooks file with Skerry's four entries, as text to copy.
    public static func snippet(hook: URL) -> String {
        let entry = [["command": command(hook: hook)]]
        let document: [String: Any] = ["version": 1, "hooks": Dictionary(uniqueKeysWithValues: events.map { ($0, entry) })]
        let data = try? JSONSerialization.data(withJSONObject: document,
                                               options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// The events that have no entry with Skerry's command in the given hooks file. Empty means the integration is in place.
    /// A missing file, or one that is not JSON, lacks all of them.
    public static func missingEvents(in file: Data?, hook: URL) -> [String] {
        let hooks = file.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?["hooks"]
        let wanted = JSONValue.string(command(hook: hook))
        return events.filter { event in
            guard case .array(let entries)? = hooks?[event] else { return true }
            return !entries.contains { $0["command"] == wanted }
        }
    }

    /// What the hook prints for Cursor. Exit code 0 means "use the JSON output" and "no output" counts as a failed hook,
    /// so there is always JSON: the documented field that lets the prompt through, and an empty object for the events
    /// whose output is optional or unused. The line never depends on whether Skerry is running.
    static func output(_ payload: JSONValue) -> Data? {
        Data((payload["hook_event_name"]?.string == "beforeSubmitPrompt" ? #"{"continue":true}"# : "{}").utf8)
    }
}

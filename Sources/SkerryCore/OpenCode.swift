import Foundation

/// OpenCode events, as forwarded by Skerry's plugin. References (read 2026-12-30):
/// https://opencode.ai/docs/build/plugins/server/ and the event schemas in https://opencode.ai/openapi.json.
/// Written from the documentation; no event was captured from a real OpenCode.
public enum OpenCodePayload {
    public static func decode(_ payload: JSONValue, requestID: UUID) -> DecodedEvent? {
        // Every event is { id, created, type, data, location? } and every session event has data.sessionID.
        guard let type = payload["type"]?.string, let data = payload["data"],
              let sessionID = data["sessionID"]?.string else { return nil }

        let event: SessionEvent
        switch type {
        // The events carry neither the prompt nor the reply.
        case "session.execution.started": event = .promptSubmitted(nil)
        case "session.execution.succeeded": event = .turnEnded(nil)
        case "session.execution.failed": event = .turnFailed
        case "session.execution.interrupted": event = .interrupted
        case "session.deleted", "session.archived": event = .sessionEnded
        case OpenCodePlugin.permissionType: event = .permissionRequested(id: requestID, toolRequest(data))
        // OpenCode has no event for "needs input". session.created is not forwarded: a session shows at its first turn.
        default: return nil
        }
        return DecodedEvent(sessionID: sessionID, cwd: payload["location"]?["directory"]?.string, event: event)
    }

    /// The fields of the `evaluate` permission hook: action, resources, metadata, message.
    private static func toolRequest(_ data: JSONValue) -> ToolRequest {
        let action = data["action"]?.string ?? "Action"
        var resources: [String] = []
        if case .array(let values)? = data["resources"] { resources = values.compactMap(\.string) }
        let detail = resources.isEmpty ? (data["metadata"] ?? .null).prettyPrinted : resources.joined(separator: "\n")
        var request = ToolRequest(toolName: action, note: data["message"]?.string, detail: clipForDisplay(detail))
        // With resources as the card's text, the metadata would otherwise be approved unseen.
        if !resources.isEmpty { request.otherInput = unshownFields(of: data["metadata"] ?? .null, shown: []) }
        switch action {
        case "shell": request.title = "Run command"
        case "edit": request.title = "Edit file"
        case "read": request.title = "Read file"
        case "webfetch": request.title = "Fetch page"
        default: break
        }
        return request
    }
}

/// The OpenCode plugin Skerry ships: one JavaScript file of Skerry's own in OpenCode's global plugin folder.
/// "OpenCode also loads direct .ts and .js files" from that folder (https://opencode.ai/docs/plugins/), so no
/// entry in the user's opencode.json is needed. Written on Install, deleted on "Remove everything", never otherwise.
public enum OpenCodePlugin {
    /// The name the plugin gives the payload of the permission hook. OpenCode's own events have other names.
    static let permissionType = "permission.evaluate"

    /// What the plugin subscribes to. Streaming events (one per token or tool step) are left out.
    public static let eventTypes = ["session.execution.started", "session.execution.succeeded", "session.execution.failed",
                                    "session.execution.interrupted", "session.deleted", "session.archived"]

    /// How long the plugin lets an unanswered card hold OpenCode. The documentation gives the hook no timeout; this is Codex's.
    static let answerLimitSeconds = 600

    public static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/opencode/plugins/skerry.js")
    }

    /// What the hook prints for the plugin to read. Nil means print nothing, which leaves OpenCode's own prompt in charge.
    static func answer(_ decision: Decision) -> Data? {
        let body: [String: Any]
        switch decision.decision {
        case .passthrough: return nil
        case .allow: body = ["effect": "allow"]
        case .deny: body = ["effect": "deny", "message": decision.message ?? "Denied from Skerry"]
        }
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    /// Writes the plugin file, creating OpenCode's `plugins` folder when it is missing.
    public static func write(to file: URL, hook: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try source(hook: hook).write(to: file, atomically: true, encoding: .utf8)
    }

    /// The plugin's text. The hook's path goes in as a JSON string, which is also a JavaScript string.
    public static func source(hook: URL) -> String {
        func literal(_ value: some Encodable) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
        }
        return template
            .replacingOccurrences(of: "__HOOK__", with: literal(hook.path))
            .replacingOccurrences(of: "__TYPES__", with: literal(eventTypes))
            .replacingOccurrences(of: "__PERMISSION__", with: literal(permissionType))
            .replacingOccurrences(of: "__ANSWER_LIMIT_MS__", with: String(answerLimitSeconds * 1000))
    }

    private static let template = #"""
    // Skerry's plugin for OpenCode. Written by the Skerry app when you click "Install OpenCode plugin" and deleted
    // by "Remove everything". It reports session events to Skerry and lets Skerry answer a permission request.
    // Contract: it never delays or breaks OpenCode. If skerry-hook is missing, slow, or fails, nothing happens.
    import { spawn } from "node:child_process"
    import { Plugin } from "@opencode/plugin"

    const hook = __HOOK__
    const eventTypes = __TYPES__

    // Runs skerry-hook with one JSON object on stdin. Resolves with what it printed, or "" after any failure.
    function send(payload, limitMs) {
      return new Promise((resolve) => {
        try {
          const text = JSON.stringify(payload)   // before the hook starts, so a payload that cannot be written starts nothing
          const child = spawn(hook, ["opencode"], { stdio: ["pipe", "pipe", "ignore"] })
          let printed = ""
          const timer = setTimeout(() => child.kill(), limitMs)
          child.on("error", () => { clearTimeout(timer); resolve("") })
          child.on("close", () => { clearTimeout(timer); resolve(printed) })
          child.stdin.on("error", () => {})
          child.stdout.setEncoding("utf8")
          child.stdout.on("data", (text) => { printed += text })
          child.stdin.end(text)
        } catch {
          resolve("")
        }
      })
    }

    export default Plugin.define({
      id: "skerry",
      async setup(ctx) {
        const stop = new AbortController()
        ;(async () => {
          try {
            for await (const event of ctx.event.subscribe({ types: eventTypes, signal: stop.signal })) {
              send(event, 5000)
            }
          } catch {}
        })()

        // Runs before OpenCode publishes its own prompt. Only a request that would ask the user goes to Skerry,
        // and only a well-formed answer changes the decision.
        const registration = ctx.permission.hook("evaluate", async (event) => {
          try {
            if (event.effect !== "ask") return
            const data = { sessionID: event.sessionID, agent: event.agent, action: event.action,
                           resources: event.resources, metadata: event.metadata, message: event.message }
            const answer = JSON.parse(await send({ type: __PERMISSION__, data }, __ANSWER_LIMIT_MS__))
            if (answer.effect === "allow") {
              event.effect = "allow"
            } else if (answer.effect === "deny") {
              event.effect = "deny"
              if (typeof answer.message === "string") event.message = answer.message
            }
          } catch {}
        })

        return () => {
          try {
            stop.abort()
            registration?.dispose?.()
          } catch {}
        }
      },
    })

    """#
}

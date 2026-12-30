import Foundation
import Testing
@testable import SkerryCore

// Fixtures in this file are written from the fields documented at https://docs.grok.com/build/agents-window/hooks,
// where cursor.com/docs redirects (read 2026-12-30). None was captured from a real Cursor run.

/// A Cursor hook payload with the documented common fields.
func cursorEvent(_ name: String, _ extra: String = "", conversation: String = "conv-123") -> String {
    #"{"conversation_id":"\#(conversation)","generation_id":"gen-1","model":"default","hook_event_name":"\#(name)","cursor_version":"3.1.0","workspace_roots":["/Users/me/projects/site"],"user_email":null,"transcript_path":null\#(extra)}"#
}

/// Feeds one Cursor hook payload through the agent's decoder and the shared reducer.
/// A Cursor hook has no agent process and reports the owning app only.
func cursorStep(_ session: Session?, _ json: String) -> Session? {
    guard let decoded = Agent.cursor.decode(payload(json), requestID: UUID()) else { return session }
    return Session.reduce(session, decoded, agent: .cursor, pid: nil,
                          terminal: TerminalInfo(bundleID: "com.example.editor"), now: Date(timeIntervalSince1970: 0))
}

private let cursorHook = URL(fileURLWithPath: "/Users/me/Library/Application Support/Skerry/cursor/bin/skerry-hook")

@Suite struct CursorPayloadTests {
    @Test func aTurnGoesThroughTheSharedReducer() {
        var session = cursorStep(nil, cursorEvent("sessionStart", #","session_id":"conv-123","is_background_agent":false"#))
        #expect(session?.state == .idle)
        #expect(session?.id == "cursor:conv-123")
        #expect(session?.displayTitle == "site")   // Cursor sends no title; the first workspace root names the row
        #expect(session?.pid == nil)

        session = cursorStep(session, cursorEvent("beforeSubmitPrompt", #","prompt":"Tidy the footer","attachments":[]"#))
        #expect(session?.state == .running)
        #expect(session?.lastPrompt == "Tidy the footer")

        session = cursorStep(session, cursorEvent("stop", #","status":"completed","loop_count":0"#))
        #expect(session?.state == .done)
        #expect(session?.lastReply == nil)   // stop carries no last message

        session = cursorStep(session, cursorEvent("sessionEnd", #","session_id":"conv-123","reason":"user_close","duration_ms":9000"#))
        #expect(session == nil)
    }

    @Test func stopStatusesAreFinishedFailedAndIdle() {
        let running = cursorStep(nil, cursorEvent("beforeSubmitPrompt", #","prompt":"go""#))
        #expect(cursorStep(running, cursorEvent("stop", #","status":"completed""#))?.state == .done)
        #expect(cursorStep(running, cursorEvent("stop", #","status":"error""#))?.state == .failed)
        #expect(cursorStep(running, cursorEvent("stop", #","status":"aborted""#))?.state == .idle)
        #expect(cursorStep(running, cursorEvent("stop"))?.state == .done)   // an unlisted status still ends the turn
    }

    @Test func sessionIDStandsInForAMissingConversationID() {
        let decoded = Agent.cursor.decode(payload(#"{"hook_event_name":"sessionStart","session_id":"s-9"}"#), requestID: UUID())
        #expect(decoded?.sessionID == "s-9")
        #expect(decoded?.cwd == nil)
    }

    @Test func eventsSkerryDoesNotRegisterAndBrokenPayloadsAreIgnored() {
        for name in ["beforeShellExecution", "beforeMCPExecution", "preToolUse", "postToolUse", "subagentStart",
                     "subagentStop", "afterAgentResponse", "workspaceOpen"] {
            #expect(Agent.cursor.decode(payload(cursorEvent(name)), requestID: UUID()) == nil)
        }
        #expect(Agent.cursor.decode(payload(#"{"hook_event_name":"stop"}"#), requestID: UUID()) == nil)
        #expect(Agent.cursor.decode(payload("[]"), requestID: UUID()) == nil)
    }
}

@Suite struct CursorHooksTests {
    @Test func theTextToCopyIsAVersionOneHooksFileWithTheFourEvents() throws {
        let document = payload(CursorHooks.snippet(hook: cursorHook))
        #expect(document["version"] == .number(1))
        guard case .object(let hooks)? = document["hooks"] else { Issue.record("no hooks object"); return }
        #expect(Set(hooks.keys) == ["sessionStart", "beforeSubmitPrompt", "stop", "sessionEnd"])
        // The path holds a space, so it is quoted; the agent's name is the hook's first argument.
        let command = #""/Users/me/Library/Application Support/Skerry/cursor/bin/skerry-hook" cursor"#
        for entries in hooks.values {
            #expect(entries == .array([.object(["command": .string(command)])]))
        }
    }

    @Test func presenceIsReadFromTheUsersFileAndNamesWhatIsMissing() {
        func missing(_ text: String?) -> [String] {
            CursorHooks.missingEvents(in: text.map { Data($0.utf8) }, hook: cursorHook)
        }
        #expect(missing(nil) == CursorHooks.events)                  // no file
        #expect(missing("not json") == CursorHooks.events)
        #expect(missing(#"{"version":1,"hooks":{}}"#) == CursorHooks.events)
        #expect(missing(CursorHooks.snippet(hook: cursorHook)).isEmpty)

        // The user's own hooks next to Skerry's do not matter.
        let command = #"\"/Users/me/Library/Application Support/Skerry/cursor/bin/skerry-hook\" cursor"#
        let own = #"{"command":"./hooks/audit.sh","timeout":5}"#
        let mixed = #"{"version":1,"hooks":{"afterFileEdit":[\#(own)],"sessionStart":[\#(own),{"command":"\#(command)"}],"beforeSubmitPrompt":[{"command":"\#(command)"}],"sessionEnd":[{"command":"\#(command)"}]}}"#
        #expect(missing(mixed) == ["stop"])
        // Lines that point at another copy of the hook are not this installation's.
        let other = URL(fileURLWithPath: "/elsewhere/skerry-hook")
        #expect(CursorHooks.missingEvents(in: Data(CursorHooks.snippet(hook: other).utf8), hook: cursorHook) == CursorHooks.events)
    }

    @Test func theHookAlwaysPrintsJSONAndNeverWaits() throws {
        func text(_ data: Data?) -> String? { data.map { String(decoding: $0, as: UTF8.self) } }
        let prompt = Data(cursorEvent("beforeSubmitPrompt", #","prompt":"go""#).utf8)
        let line = try #require(Hook.envelopeLine(input: prompt, agent: .cursor, pid: nil, terminal: terminal))
        #expect(!line.wantsReply)
        #expect(text(line.plainOutput) == #"{"continue":true}"#)
        for name in ["sessionStart", "stop", "sessionEnd"] {
            let other = try #require(Hook.envelopeLine(input: Data(cursorEvent(name).utf8), agent: .cursor, pid: nil, terminal: terminal))
            #expect(!other.wantsReply)
            #expect(text(other.plainOutput) == "{}")
        }
        // Skerry not running: the prompt is still let through, with the same line.
        let noApp = Hook.run(input: prompt, agent: .cursor, pid: nil, terminal: terminal, socketPath: "/nonexistent/skerry.sock")
        #expect(text(noApp) == #"{"continue":true}"#)
        // Input that cannot be read prints nothing; Cursor lets the action proceed after a failed hook.
        #expect(Hook.run(input: Data("oops".utf8), agent: .cursor, pid: nil, terminal: terminal, socketPath: "/nonexistent/skerry.sock") == nil)
        // The other agents still print nothing when there is no decision.
        #expect(Hook.envelopeLine(input: Data(codexEvent("Stop").utf8), agent: .codex, pid: 7, terminal: terminal)?.plainOutput == nil)
    }
}

@Suite struct NewAgentTests {
    private let environment = ["__CFBundleIdentifier": "com.example.editor", "TERM_PROGRAM": "ghostty", "TMUX_PANE": "%3",
                               "TMUX": "/private/tmp/tmux-501/default,123,0", "ITERM_SESSION_ID": "w0t1p0"]

    @Test func hooksOutsideTheSessionsTerminalReportTheOwningAppOnly() {
        // Started by a desktop app or by a server every terminal shares: a tty or pane found there is some other tab's.
        for agent in [Agent.cursor, .opencode] {
            #expect(agent.terminal(environment: environment, tty: "/dev/ttys004") == TerminalInfo(bundleID: "com.example.editor"))
            #expect(agent.terminal(environment: [:], tty: nil) == TerminalInfo())
        }
        for agent in [Agent.claude, .codex] {
            let info = agent.terminal(environment: environment, tty: "/dev/ttys004")
            #expect(info.tty == "/dev/ttys004")
            #expect(info.tmuxPane == "%3")
        }
    }

    @Test func noProcessIsWatchedForCursorAndOnlyTheServerForOpenCode() {
        #expect(!Agent.cursor.isAgentExecutable("/Applications/Cursor.app/Contents/MacOS/Cursor"))
        #expect(Agent.opencode.isAgentExecutable("/Users/me/.opencode/bin/opencode"))
        #expect(!Agent.opencode.isAgentExecutable("/opt/homebrew/bin/node"))
        #expect(!Agent.opencode.isAgentExecutable("/Users/me/Library/Application Support/Skerry/opencode/bin/skerry-hook"))
    }

    @Test func noCommandInstallsOrRemovesTheseTwo() {
        let support = URL(fileURLWithPath: "/Users/me/Library/Application Support/Skerry")
        for agent in [Agent.cursor, .opencode] {
            let folder = support.appending(path: agent.marketplaceFolder)
            #expect(agent.installCommands(marketplace: folder).isEmpty)
            #expect(agent.removeCommands.isEmpty)
            #expect(agent.pluginFiles(version: "0.1.0").isEmpty)
            #expect(agent.hookBinary(in: folder).path == "/Users/me/Library/Application Support/Skerry/\(agent.rawValue)/bin/skerry-hook")
        }
        #expect(CursorHooks.userFile.path.hasSuffix("/.cursor/hooks.json"))
        #expect(OpenCodePlugin.file.path.hasSuffix("/.config/opencode/plugins/skerry.js"))
    }

    @Test func aCardHoldsOpenCodeAndNeverCursor() {
        #expect(Agent.opencode.promptWaitsForHook)
        #expect(!Agent.cursor.promptWaitsForHook)
        #expect(Agent.cursor.permissionOutput(Decision(.allow)) == nil)
    }
}

import Foundation
import Testing
@testable import SkerryCore

func payload(_ json: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
}

/// Feeds one Claude Code hook payload through decoding and the reducer.
func step(_ session: Session?, _ json: String, id: UUID = UUID(), pid: Int32? = 100) -> Session? {
    guard let decoded = ClaudePayload.decode(payload(json), requestID: id) else { return session }
    return Session.reduce(session, decoded, agent: "claude", pid: pid,
                          terminal: TerminalInfo(bundleID: "com.example.term"), now: Date(timeIntervalSince1970: 0))
}

func event(_ name: String, _ extra: String = "") -> String {
    #"{"hook_event_name":"\#(name)","session_id":"s1","cwd":"/Users/me/projects/demo"\#(extra)}"#
}

@Suite struct SessionTests {
    @Test func turnLifecycle() {
        var session = step(nil, event("SessionStart"))
        #expect(session?.state == .idle)
        #expect(session?.id == "claude:s1")
        #expect(session?.pid == 100)
        #expect(session?.terminal.bundleID == "com.example.term")

        session = step(session, event("UserPromptSubmit", #","session_title":"Fix login""#))
        #expect(session?.state == .running)
        #expect(session?.displayTitle == "Fix login")

        session = step(session, event("Stop"))
        #expect(session?.state == .done)
        session = step(session, event("UserPromptSubmit"))
        session = step(session, event("StopFailure"))
        #expect(session?.state == .failed)
        session = step(session, event("Interrupt"))
        #expect(session?.state == .idle)
        #expect(step(session, event("SessionEnd")) == nil)
    }

    @Test func unknownSessionIsCreatedByAnyEvent() {
        let session = step(nil, event("UserPromptSubmit"))
        #expect(session?.state == .running)
        #expect(session?.displayTitle == "demo")   // falls back to the folder name
    }

    @Test func endOfUnknownSessionCreatesNothing() {
        #expect(step(nil, event("SessionEnd")) == nil)
    }

    @Test func permissionRequestsStackAndResolve() {
        let first = UUID(), second = UUID()
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"npm test"}"#), id: first)
        session = step(session, event("PermissionRequest", #","tool_name":"Edit","tool_input":{"file_path":"/tmp/a.txt","old_string":"a"}"#), id: second)
        #expect(session?.state == .needsApproval)
        #expect(session?.needsUser == true)
        #expect(session?.pending.map(\.request.toolName) == ["Bash", "Edit"])
        #expect(session?.pending.map(\.request.detail) == ["npm test", "/tmp/a.txt"])

        session?.resolvePermission(id: first)
        #expect(session?.state == .needsApproval)
        session?.resolvePermission(id: second)
        #expect(session?.state == .running)   // the turn carries on
    }

    @Test func subagentEventsNeverChangeTheMainTurn() {
        let sub = #","agent_id":"a1","agent_type":"Explore""#
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("SubagentStart", sub))
        #expect(session?.subagents == 1)
        #expect(session?.state == .running)

        session = step(session, event("Stop"))
        session = step(session, event("SessionStart", sub))
        #expect(session?.state == .done)
        session = step(session, event("SessionEnd", sub))
        #expect(session != nil)   // a subagent ending is not the session ending

        session = step(session, event("SubagentStop", sub))
        session = step(session, event("SubagentStop", sub))
        #expect(session?.subagents == 0)   // never negative
    }

    @Test func subagentPermissionRequestOnUnknownSessionStillShows() {
        let id = UUID()
        let session = step(nil, event("PermissionRequest", #","agent_id":"a1","agent_type":"Explore","tool_name":"Bash","tool_input":{"command":"ls"}"#), id: id)
        #expect(session?.state == .needsApproval)
        #expect(session?.pending.first?.id == id)
        #expect(session?.pending.first?.request.agentType == "Explore")
    }

    @Test func compactionDoesNotResetARunningTurn() {
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("SessionStart", #","source":"compact""#))
        #expect(session?.state == .running)
    }

    @Test func resumeAdoptsTheNewProcess() {
        var session = step(nil, event("SessionStart"), pid: 100)
        session = step(session, event("UserPromptSubmit"), pid: 200)
        #expect(session?.pid == 100)   // only SessionStart may move a session to another process
        session = step(session, event("SessionStart", #","source":"resume""#), pid: 300)
        #expect(session?.pid == 300)
    }

    @Test func inputNeededIsClearedByTheNextPrompt() {
        var session = step(nil, event("Notification", #","message":"Pick an option""#))
        #expect(session?.state == .needsInput)
        #expect(session?.inputMessage == "Pick an option")
        session = step(session, event("UserPromptSubmit"))
        #expect(session?.state == .running)
        #expect(session?.inputMessage == nil)
    }

    @Test func attentionRankOrdersNeedsUserFirst() {
        let waiting = step(step(nil, event("UserPromptSubmit")), event("PermissionRequest", #","tool_name":"Bash","tool_input":{}"#))!
        let running = step(nil, event("UserPromptSubmit"))!
        let done = step(running, event("Stop"))!
        let idle = step(nil, event("SessionStart"))!
        #expect([waiting, running, done, idle].map(\.attentionRank) == [0, 1, 2, 3])
    }
}

@Suite struct ClaudePayloadTests {
    @Test func unknownEventsAndMissingSessionAreIgnored() {
        #expect(ClaudePayload.decode(payload(event("PreToolUse")), requestID: UUID()) == nil)
        #expect(ClaudePayload.decode(payload(#"{"hook_event_name":"Stop"}"#), requestID: UUID()) == nil)
        #expect(ClaudePayload.decode(payload("[1,2]"), requestID: UUID()) == nil)
    }

    func request(_ tool: String, _ input: String) -> ToolRequest? {
        let decoded = ClaudePayload.decode(payload(event("PermissionRequest", #","tool_name":"\#(tool)","tool_input":\#(input)"#)), requestID: UUID())
        guard case .permissionRequested(_, let request)? = decoded?.event else { return nil }
        return request
    }

    @Test func cardsDescribeTheToolInTheUsersWords() {
        let bash = request("Bash", #"{"command":"npm test","description":"Run the unit tests"}"#)
        #expect(bash?.title == "Run command")
        #expect(bash?.detail == "npm test")
        #expect(bash?.note == "Run the unit tests")

        let edit = request("Edit", #"{"file_path":"/tmp/a.txt","old_string":"cat","new_string":"dog"}"#)
        #expect(edit?.title == "Edit file")
        #expect(edit?.detail == "/tmp/a.txt")
        #expect(edit?.removed == "cat")
        #expect(edit?.added == "dog")

        let write = request("Write", #"{"file_path":"/tmp/b.txt","content":"hello"}"#)
        #expect(write?.title == "Write file")
        #expect(write?.added == "hello")
        #expect(write?.removed == nil)

        #expect(request("WebFetch", #"{"url":"https://example.com/a","prompt":"summarise"}"#)?.detail == "https://example.com/a")
        #expect(request("WebSearch", #"{"query":"swift testing"}"#)?.detail == "swift testing")
    }

    @Test func unknownToolsShowTheirNameAndInputAsJSON() {
        let other = request("mcp__db__query", #"{"sql":"select 1"}"#)
        #expect(other?.title == "mcp__db__query")
        #expect(other?.detail.contains(#""sql" : "select 1""#) == true)
    }

    @Test func veryLongFileContentIsClippedForDisplay() {
        let long = String(repeating: "x", count: 10_000)
        #expect(request("Write", #"{"file_path":"/tmp/c.txt","content":"\#(long)"}"#)?.added?.count == 4002)
    }

    @Test func promptAndReplyAreKeptForTheRow() {
        var session = step(nil, event("UserPromptSubmit", #","prompt":"add tests for the tokenizer""#))
        #expect(session?.lastPrompt == "add tests for the tokenizer")
        #expect(session?.finishedAt == nil)
        session = step(session, event("Stop", #","last_assistant_message":"Added 12 tests.""#))
        #expect(session?.lastReply == "Added 12 tests.")
        #expect(session?.finishedAt == Date(timeIntervalSince1970: 0))
        session = step(session, event("UserPromptSubmit"))
        #expect(session?.finishedAt == nil)
        #expect(session?.lastPrompt == "add tests for the tokenizer")   // an event without text keeps the last one
    }

    @Test func nonASCIIPathsSurviveARoundTrip() throws {
        let json = #"{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/Users/me/プロジェクト/デモ"}"#
        let envelope = Envelope(agent: "claude", pid: 1, terminal: TerminalInfo(), payload: payload(json))
        let decodedEnvelope = try JSONDecoder().decode(Envelope.self, from: JSONEncoder().encode(envelope))
        let session = Session.reduce(nil, ClaudePayload.decode(decodedEnvelope.payload, requestID: UUID())!, agent: "claude",
                                     pid: 1, terminal: TerminalInfo(), now: Date())
        #expect(session?.cwd == "/Users/me/プロジェクト/デモ")
        #expect(session?.displayTitle == "デモ")
    }

    @Test func permissionOutputMatchesTheDocumentedShape() {
        func text(_ decision: Decision) -> String? {
            ClaudeOutput.permission(decision).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(text(Decision(.allow)) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        #expect(text(Decision(.deny, message: "no")) == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"no"},"hookEventName":"PermissionRequest"}}"#)
        #expect(text(Decision(.passthrough)) == nil)
    }

    @Test func jumpTargetsAreValidatedBeforeUse() {
        #expect(TerminalTarget.isTmuxPane("%26"))
        #expect(!TerminalTarget.isTmuxPane("%"))
        #expect(!TerminalTarget.isTmuxPane("%1; kill-server"))
        #expect(!TerminalTarget.isTmuxPane("26"))
        #expect(TerminalTarget.isDevicePath("/dev/ttys003"))
        #expect(!TerminalTarget.isDevicePath("/dev/"))
        #expect(!TerminalTarget.isDevicePath("/dev/../etc/passwd"))
        #expect(!TerminalTarget.isDevicePath("/dev/ttys003\" then"))
    }

    @Test func mostRecentTmuxClientWins() {
        #expect(TerminalTarget.mostRecentTmuxClient("1767090000 /dev/ttys001\n1767090200 /dev/ttys004\n1767090100 /dev/ttys002\n") == "/dev/ttys004")
        #expect(TerminalTarget.mostRecentTmuxClient("") == nil)   // no client attached
        #expect(TerminalTarget.mostRecentTmuxClient("garbage\n12 not-a-device\n") == nil)
    }

    @Test func terminalInfoReadsTheHookEnvironment() {
        let info = TerminalInfo(environment: ["__CFBundleIdentifier": "com.mitchellh.ghostty", "TERM_PROGRAM": "tmux",
                                              "TMUX": "/private/tmp/tmux-502/default,4242,0", "TMUX_PANE": "%3",
                                              "ITERM_SESSION_ID": "w0t1p0"], tty: "/dev/ttys003")
        #expect(info == TerminalInfo(bundleID: "com.mitchellh.ghostty", termProgram: "tmux", tty: "/dev/ttys003",
                                     tmuxPane: "%3", tmuxSocket: "/private/tmp/tmux-502/default", itermSession: "w0t1p0"))
        #expect(TerminalInfo(environment: [:], tty: nil) == TerminalInfo())
    }
}

import Foundation
import Testing
@testable import SkerryCore

func payload(_ json: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
}

/// Feeds one Claude Code hook payload through decoding and the reducer.
func step(_ session: Session?, _ json: String, id: UUID = UUID(), pid: Int32? = 100) -> Session? {
    guard let decoded = ClaudePayload.decode(payload(json), requestID: id) else { return session }
    return Session.reduce(session, decoded, agent: .claude, pid: pid,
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
        #expect(session?.base == .done)
        session = step(session, event("SessionEnd", sub))
        #expect(session != nil)   // a subagent ending is not the session ending

        session = step(session, event("SubagentStop", sub))
        session = step(session, event("SubagentStop", sub))
        #expect(session?.subagents == 0)   // never negative
    }

    @Test func aTurnThatEndedIsRunningUntilItsLastSubagentStops() throws {
        func reduce(_ session: Session?, _ json: String, _ seconds: TimeInterval) throws -> Session {
            let decoded = try #require(ClaudePayload.decode(payload(json), requestID: UUID()))
            return try #require(Session.reduce(session, decoded, agent: .claude, pid: nil, terminal: TerminalInfo(),
                                               now: Date(timeIntervalSince1970: seconds)))
        }
        let sub = #","agent_id":"a1","agent_type":"Explore""#
        var session = try reduce(nil, event("UserPromptSubmit"), 100)
        session = try reduce(session, event("SubagentStart", sub), 110)
        session = try reduce(session, event("SubagentStart", sub), 111)
        session = try reduce(session, event("Stop"), 120)
        let turnEnd = try #require(session.finishedAt)
        #expect(session.state == .running)   // the main turn ended, two subagents work on
        #expect(!session.canDismiss)
        #expect(!session.canArchive(finishedAt: turnEnd))

        session = try reduce(session, event("SubagentStop", sub), 130)
        #expect(session.state == .running)
        session = try reduce(session, event("SubagentStop", sub), 140)
        #expect(session.state == .done)
        #expect(session.finishedAt == Date(timeIntervalSince1970: 140))   // finished when the last one stopped
        #expect(!session.canArchive(finishedAt: turnEnd))   // the turn's own archive action does nothing

        session = try reduce(session, event("SubagentStop", sub), 150)
        #expect(session.finishedAt == Date(timeIntervalSince1970: 140))   // a stray stop moves nothing

        var failed = try reduce(nil, event("SubagentStart", sub), 100)
        failed = try reduce(failed, event("StopFailure"), 110)
        #expect(failed.state == .failed)   // a failure is not hidden by a subagent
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
        #expect(ClaudePayload.decode(payload(event("PostToolUse")), requestID: UUID()) == nil)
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

    @Test func noInputFieldIsLeftOffTheCard() {
        // Fields with a place of their own are not repeated; every other one is listed.
        let bash = request("Bash", #"{"command":"ls","description":"List","run_in_background":true,"timeout":null}"#)
        #expect(bash?.detail == "ls")
        #expect(bash?.otherInput?.contains(#""run_in_background" : true"#) == true)
        #expect(bash?.otherInput?.contains("command") == false)
        #expect(bash?.otherInput?.contains("description") == false)
        #expect(bash?.otherInput?.contains("timeout") == false)   // null asks for nothing
        #expect(request("Bash", #"{"command":"ls","description":"List"}"#)?.otherInput == nil)

        #expect(request("Edit", #"{"file_path":"/tmp/a.txt","old_string":"a","new_string":"b","replace_all":true}"#)?
            .otherInput?.contains(#""replace_all" : true"#) == true)
        #expect(request("WebFetch", #"{"url":"https://example.com/a","prompt":"summarise"}"#)?
            .otherInput?.contains(#""prompt" : "summarise""#) == true)
        // A tool Skerry does not know, with a path: the path is the text, the rest is still listed.
        let unknown = request("mcp__fs__write", #"{"file_path":"/tmp/a.txt","mode":"0777"}"#)
        #expect(unknown?.detail == "/tmp/a.txt")
        #expect(unknown?.otherInput?.contains(#""mode" : "0777""#) == true)
        // The whole input as the text leaves nothing over.
        #expect(request("mcp__db__query", #"{"sql":"select 1"}"#)?.otherInput == nil)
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
        let session = Session.reduce(nil, ClaudePayload.decode(decodedEnvelope.payload, requestID: UUID())!, agent: .claude,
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

    @Test func tabScriptsTakeTheTTYAsAnArgumentAndNeverCreateAWindow() {
        let tty = "/dev/ttys042"
        #expect(Set(TerminalTarget.tabScripts.keys) == ["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal"])
        for (bundleID, script) in TerminalTarget.tabScripts {
            let focus = TerminalTarget.osascriptArguments(script.focus, tty: tty)
            #expect(focus.last == tty)
            #expect(!focus.dropLast().contains { $0.contains(tty) })   // never inside the script text
            #expect(focus.contains("with timeout of 3 seconds"))
            let front = TerminalTarget.osascriptArguments(script.front)
            #expect(front.last == "end run")
            for line in script.focus + script.front {
                let lowered = line.lowercased()
                // Hard rule 5: nothing that opens a window or a tab, in any of the three dictionaries.
                for word in ["create", "new window", "new tab", "make", "do script", "split", "activate", "launch"] {
                    #expect(!lowered.contains(word), "\(bundleID): \(line)")
                }
            }
            #expect((script.focus + script.front).contains { $0.contains("application id \"\(bundleID)\"") })
        }
        #expect(TerminalTarget.tabScripts["com.microsoft.VSCode"] == nil)   // app-level jump only
    }

    @Test func watchedOnlyWhenTheFrontTabIsTheSessionsTab() {
        #expect(TerminalTarget.isFrontTab("/dev/ttys003\n", among: ["/dev/ttys003"]))
        #expect(!TerminalTarget.isFrontTab("/dev/ttys004\n", among: ["/dev/ttys003"]))
        #expect(!TerminalTarget.isFrontTab("", among: [""]))
        #expect(!TerminalTarget.isFrontTab("execution error: not allowed", among: ["/dev/ttys003"]))
        #expect(!TerminalTarget.isFrontTab("/dev/ttys003", among: []))
    }

    @Test func tmuxAnswerGivesTheClientsThatShowThePane() {
        #expect(TerminalTarget.tmuxClientsShowingPane("1 /dev/ttys003,/dev/ttys007\n") == ["/dev/ttys003", "/dev/ttys007"])
        #expect(TerminalTarget.tmuxClientsShowingPane("1 /dev/ttys003 /dev/ttys007") == ["/dev/ttys003", "/dev/ttys007"])
        #expect(TerminalTarget.tmuxClientsShowingPane("0 /dev/ttys003\n") == [])   // another pane is the active one
        #expect(TerminalTarget.tmuxClientsShowingPane("1 \n") == [])               // no client views the window
        #expect(TerminalTarget.tmuxClientsShowingPane("1 client-12,client-13") == [])   // names that are not ttys
        #expect(TerminalTarget.tmuxClientsShowingPane("no server running") == [])
    }

    @Test func onlyFinishedAndFailedRowsCanBeDismissed() {
        let idle = step(nil, event("SessionStart"))
        let running = step(idle, event("UserPromptSubmit"))
        let done = step(running, event("Stop"))
        let failed = step(running, event("StopFailure"))
        #expect(idle?.canDismiss == false)
        #expect(running?.canDismiss == false)
        #expect(done?.canDismiss == true)
        #expect(failed?.canDismiss == true)
        let asking = step(done, event("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"ls"}"#))
        #expect(asking?.canDismiss == false)
    }

    @Test func archiveTakesOnlyAFinishedTurnThatNothingTouched() throws {
        let done = try #require(step(step(nil, event("UserPromptSubmit")), event("Stop")))
        let stamp = try #require(done.finishedAt)
        #expect(done.canArchive(finishedAt: stamp))
        #expect(!done.canArchive(finishedAt: stamp.addingTimeInterval(-60)))   // an earlier turn's delayed action
        let again = try #require(step(done, event("UserPromptSubmit")))
        #expect(!again.canArchive(finishedAt: stamp))
        let asking = try #require(step(done, event("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"ls"}"#)))
        #expect(!asking.canArchive(finishedAt: stamp))
        let failed = try #require(step(step(nil, event("UserPromptSubmit")), event("StopFailure")))
        #expect(!failed.canArchive(finishedAt: try #require(failed.finishedAt)))   // a failure stays until dismissed
    }

    @Test func shortcutTargetStaysUntilResolvedAndArmsAfterADelay() throws {
        let first = UUID(), second = UUID(), start = Date(timeIntervalSince1970: 1_000)
        #expect(ShortcutTarget.next(after: nil, pending: [], now: start) == nil)
        let target = try #require(ShortcutTarget.next(after: nil, pending: [first], now: start))
        #expect(target == ShortcutTarget(id: first, since: start))
        // A request that arrives later, even one shown above it, does not take its place.
        #expect(ShortcutTarget.next(after: target, pending: [second, first], now: start.addingTimeInterval(5)) == target)
        #expect(!target.isArmed(at: start.addingTimeInterval(0.5)))
        #expect(target.isArmed(at: start.addingTimeInterval(1)))
        // Once it is resolved the next card becomes the target and starts unarmed.
        let later = start.addingTimeInterval(9)
        let next = try #require(ShortcutTarget.next(after: target, pending: [second], now: later))
        #expect(next == ShortcutTarget(id: second, since: later))
        #expect(!next.isArmed(at: later.addingTimeInterval(0.2)))
        #expect(ShortcutTarget.next(after: next, pending: [], now: later) == nil)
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

import Foundation
import Testing
@testable import SkerryCore

// Milestone 6 (spec 4.13): the tool a session is using, questions, the line diff, and the row's age.
// Fixtures are written from the documented fields; none was captured from a real run.

private func tool(_ name: String, _ input: String, extra: String = "") -> String {
    event("PreToolUse", #","tool_name":"\#(name)","tool_input":\#(input)\#(extra)"#)
}

private let oneQuestion = #"{"questions":[{"question":"Which branch?","header":"Branch","multiSelect":false,"options":[{"label":"main","description":"Next release"},{"label":"release-0.2"}]}]}"#

private func question(_ input: String) -> ToolRequest? {
    let decoded = ClaudePayload.decode(payload(event("PermissionRequest", #","tool_name":"AskUserQuestion","tool_input":\#(input)"#)),
                                       requestID: UUID())
    guard case .permissionRequested(_, let request)? = decoded?.event else { return nil }
    return request
}

@Suite struct ActivityTests {
    @Test func eachToolHasItsWords() {
        func words(_ name: String, _ input: String) -> String { ToolActivity.label(tool: name, input: payload(input)) }
        #expect(words("Bash", #"{"command":"npm test\nnpm run lint"}"#) == "Running npm test")
        #expect(words("Bash", #"{"command":"npm test","description":"Run the tests"}"#) == "Run the tests")
        #expect(words("Edit", #"{"file_path":"/a/src/middleware.ts"}"#) == "Editing middleware.ts")
        #expect(words("Write", #"{"file_path":"/a/src/middleware.ts"}"#) == "Writing middleware.ts")
        #expect(words("Read", #"{"file_path":"/a/README.md"}"#) == "Reading README.md")
        #expect(words("NotebookEdit", #"{"notebook_path":"/a/plot.ipynb"}"#) == "Editing plot.ipynb")
        #expect(words("Grep", #"{"pattern":"TODO"}"#) == "Searching for TODO")
        #expect(words("Glob", #"{"pattern":"**/*.swift"}"#) == "Finding **/*.swift")
        #expect(words("WebFetch", #"{"url":"https://example.com/a"}"#) == "Fetching https://example.com/a")
        #expect(words("WebSearch", #"{"query":"swift diff"}"#) == "Searching the web for swift diff")
        #expect(words("Task", "{}") == "Starting a subagent")
        #expect(words("AskUserQuestion", oneQuestion) == "Asking a question")
        #expect(words("apply_patch", #"{"command":"*** Begin Patch"}"#) == "Editing files")
        // A tool's input may start with "<"; only prompts skip such lines.
        #expect(words("Grep", #"{"pattern":"<Button"}"#) == "Searching for <Button")
        // An unknown tool, or a known one without its field, shows by name.
        #expect(words("mcp__db__query", #"{"sql":"select 1"}"#) == "mcp__db__query")
        #expect(words("Edit", "{}") == "Edit")
        #expect(words("Bash", #"{"command":"\#(String(repeating: "x", count: 200))"}"#).count == 80)
    }

    @Test func aToolCallShowsOnARunningSessionAndIsClearedWithTheTurn() {
        var session = step(nil, event("UserPromptSubmit", #","prompt":"fix it""#))
        session = step(session, tool("Edit", #"{"file_path":"/a/b.ts"}"#))
        #expect(session?.state == .running)
        #expect(session?.activity == "Editing b.ts")
        session = step(session, event("Stop"))
        #expect(session?.state == .done)
        #expect(session?.activity == nil)
        // Background hooks are not ordered: a tool call that arrives after the end must not bring the turn back.
        session = step(session, tool("Read", #"{"file_path":"/a/c.ts"}"#))
        #expect(session?.state == .done)
        // The next prompt clears what the late event left.
        session = step(session, event("UserPromptSubmit", #","prompt":"again""#))
        #expect(session?.activity == nil)
    }

    @Test func aLateToolCallDoesNotBringAnInterruptedTurnBack() {
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("Interrupt"))
        session = step(session, tool("Bash", #"{"command":"ls"}"#))
        #expect(session?.state == .idle)
        // After SessionStart alone no prompt was seen, so a tool call means a turn Skerry missed the start of.
        #expect(step(step(nil, event("SessionStart")), tool("Bash", #"{"command":"ls"}"#))?.state == .running)
    }

    @Test func aToolCallProvesThatAnIdleOrWaitingSessionRuns() {
        // First seen in the middle of a turn.
        #expect(step(nil, tool("Bash", #"{"command":"ls"}"#))?.state == .running)
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("Notification", #","message":"Claude needs your input""#))
        #expect(session?.state == .needsInput)
        session = step(session, tool("Bash", #"{"command":"ls"}"#))
        #expect(session?.state == .running)
        #expect(session?.inputMessage == nil)
    }

    @Test func aSubagentsToolCallChangesNothing() {
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, tool("Edit", #"{"file_path":"/a/b.ts"}"#))
        session = step(session, tool("Bash", #"{"command":"ls"}"#, extra: #","agent_id":"x1""#))
        #expect(session?.activity == "Editing b.ts")
    }

    @Test func codexToolCallsUseTheSameWords() {
        var session = codexStep(nil, codexEvent("UserPromptSubmit", #","prompt":"go""#))
        session = codexStep(session, codexEvent("PreToolUse", #","tool_name":"Bash","tool_input":{"command":"cargo test"}"#))
        #expect(session?.activity == "Running cargo test")
        session = codexStep(session, codexEvent("PreToolUse", #","tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch"}"#))
        #expect(session?.activity == "Editing files")
    }

    @Test func bothPluginsRegisterPreToolUseInTheBackground() throws {
        for document in [ClaudePlugin.hooksDocument(), CodexPlugin.hooksDocument()] {
            let hooks = try #require(document["hooks"] as? [String: [[String: Any]]])
            let hook = try #require((hooks["PreToolUse"]?.first?["hooks"] as? [[String: Any]])?.first)
            #expect(hook["async"] as? Bool == true)
            #expect(hooks["PostToolUse"] == nil)
        }
    }
}

@Suite struct QuestionTests {
    @Test func aQuestionIsNeverAnApproval() throws {
        let id = UUID()
        var session = step(nil, event("UserPromptSubmit"))
        session = step(session, event("PermissionRequest", #","tool_name":"AskUserQuestion","tool_input":\#(oneQuestion)"#), id: id)
        #expect(session?.state == .needsInput)
        #expect(session?.needsUser == true)
        let request = try #require(session?.pending.first?.request)
        #expect(request.questions == [Question(text: "Which branch?",
                                               options: [.init(label: "main", description: "Next release"),
                                                         .init(label: "release-0.2", description: nil)],
                                               multiSelect: false)])
        // Allow and deny mean nothing here: a plain allow would let the tool run without an answer.
        #expect(request.decision(for: .allow) == nil)
        #expect(request.decision(for: .deny) == nil)
        // An approval pending beside it outranks it.
        session = step(session, event("PermissionRequest", #","tool_name":"Bash","tool_input":{"command":"ls"}"#))
        #expect(session?.state == .needsApproval)
    }

    @Test func theAnswerIsTheInputAsItArrivedPlusTheChosenLabel() throws {
        let request = try #require(question(oneQuestion))
        let decision = try #require(request.answer("release-0.2"))
        #expect(decision.decision == .allow)
        var expected = payload(oneQuestion)
        guard case .object(var fields) = expected else { return }
        fields["answers"] = .object(["Which branch?": .string("release-0.2")])
        expected = .object(fields)
        #expect(decision.updatedInput == expected)
        #expect(request.decision(for: .option(1)) == decision)
        #expect(request.decision(for: .option(2)) == nil)   // no third option

        // What the hook prints: the documented allow with updatedInput inside the decision.
        let printed = try #require(Agent.claude.permissionOutput(decision))
        let output = try JSONDecoder().decode(JSONValue.self, from: printed)
        #expect(output["hookSpecificOutput"]?["hookEventName"]?.string == "PermissionRequest")
        #expect(output["hookSpecificOutput"]?["decision"]?["behavior"]?.string == "allow")
        #expect(output["hookSpecificOutput"]?["decision"]?["updatedInput"] == expected)
        // The decision survives the socket.
        #expect(try JSONDecoder().decode(Decision.self, from: JSONEncoder().encode(decision)) == decision)
    }

    @Test func onlyOneQuestionWithOneChoiceCanBeAnsweredHere() throws {
        let two = #"{"questions":[{"question":"A?","options":[{"label":"x"}]},{"question":"B?","options":[{"label":"y"}]}]}"#
        let multi = #"{"questions":[{"question":"A?","multiSelect":true,"options":[{"label":"x"},{"label":"y"}]}]}"#
        // One part that cannot be read must not make two questions look like one.
        let broken = #"{"questions":[{"question":"A?","options":[{"label":"x"}]},{"options":[{"label":"y"}]}]}"#
        // A multiSelect that is not a boolean cannot be read, so it is not taken for "one choice".
        let odd = #"{"questions":[{"question":"A?","multiSelect":"true","options":[{"label":"x"}]}]}"#
        for input in [two, multi, broken, odd, "{}"] {
            let request = try #require(question(input))
            #expect(request.questions != nil)   // still a question: no Allow
            #expect(request.answerableQuestion == nil)
            #expect(request.answer("x") == nil)
            #expect(request.decision(for: .option(0)) == nil)
            #expect(request.decision(for: .allow) == nil)
        }
        #expect(question(broken)?.questions == [])
        // Through a hook that cannot pass the answer on, the app withholds the input.
        var old = try #require(question(oneQuestion))
        old.input = nil
        #expect(old.answer("main") == nil)
    }

    @Test func numberKeysMeanNothingOnAnApproval() {
        let request = ToolRequest(toolName: "Bash", detail: "ls")
        #expect(request.decision(for: .allow) == Decision(.allow))
        #expect(request.decision(for: .deny) == Decision.denied)
        #expect(request.decision(for: .option(0)) == nil)
    }

    @Test func aResolvedQuestionSendsAWaitingSessionBackToRunning() throws {
        let id = UUID()
        var session = try #require(step(nil, event("UserPromptSubmit")))
        session = try #require(step(session, event("PermissionRequest", #","tool_name":"AskUserQuestion","tool_input":\#(oneQuestion)"#), id: id))
        session = try #require(step(session, event("Notification", #","message":"Claude needs your input""#)))
        // Handed back to the terminal, or withdrawn: the question is still open there, so the session still waits.
        var handedBack = session
        handedBack.resolvePermission(id: id)
        #expect(handedBack.state == .needsInput)
        // Answered from the island: the question was what the session waited for.
        session.questionAnswered()
        session.resolvePermission(id: id)
        #expect(session.state == .running)
        #expect(session.inputMessage == nil)
    }

    @Test func anOlderHookCannotCarryAnAnswer() throws {
        let json = event("PermissionRequest", #","tool_name":"AskUserQuestion","tool_input":\#(oneQuestion)"#)
        func request(v: Int) -> ToolRequest? {
            let envelope = Envelope(v: v, agent: "claude", pid: nil, terminal: TerminalInfo(), payload: payload(json))
            guard case .permissionRequested(_, let request)? = Agent.claude.decode(envelope, requestID: UUID())?.event else { return nil }
            return request
        }
        let old = try #require(request(v: 1))
        #expect(old.questions?.count == 1)   // still a question: no Allow
        #expect(old.answerableQuestion == nil)
        #expect(old.answer("main") == nil)
        #expect(try #require(request(v: 2)).answer("main") != nil)
        // This build's hook says 2.
        let line = try #require(Hook.envelopeLine(input: Data(json.utf8), agent: .claude, pid: nil, terminal: TerminalInfo()))
        #expect(try JSONDecoder().decode(Envelope.self, from: line.data).v == 2)
        #expect(Envelope.currentVersion == 2)
    }

    @Test func anAnswerThatWouldNotFitOneSocketWriteGoesToTheTerminal() throws {
        let long = String(repeating: "x", count: 5000)
        let big = #"{"questions":[{"question":"Which?","options":[{"label":"a","description":"\#(long)"},{"label":"b"}]}]}"#
        let request = try #require(question(big))
        #expect(request.questions?.count == 1)
        #expect(request.answerableQuestion == nil)
        #expect(request.answer("a") == nil)
    }
}

@Suite struct DiffTests {
    private func marks(_ removed: String?, _ added: String?) -> [String] {
        lineDiff(removed: removed, added: added).map {
            ($0.kind == .removed ? "-" : $0.kind == .added ? "+" : " ") + $0.text
        }
    }

    @Test func sharedLinesStayPlainAndChangedLinesAreMarked() {
        #expect(marks("a\nb\nc", "a\nB\nc") == [" a", "-b", "+B", " c"])
        #expect(marks("f() {\n  return x\n}", "f() {\n  check()\n  return x\n}") == [" f() {", "+  check()", "   return x", " }"])
        #expect(marks("a\nb", "a") == [" a", "-b"])
        #expect(marks("same", "same") == [" same"])
    }

    @Test func aWriteIsAllPutInAndNothingIsNothing() {
        #expect(marks(nil, "a\nb") == ["+a", "+b"])
        #expect(marks("a", nil) == ["-a"])
        #expect(marks(nil, nil).isEmpty)
        #expect(marks("", "").isEmpty)
    }

    @Test func linesEndWhereAnyNewlineIsAndAreComparedByteForByte() {
        #expect(marks("a\r\nb\r\nc", "a\r\nB\r\nc") == [" a", "-b", "+B", " c"])
        // The same character spelled two ways is a change to the file.
        #expect(marks("caf\u{E9}", "cafe\u{301}") == ["-caf\u{E9}", "+cafe\u{301}"])
    }

    @Test func manyLinesTakenOutNeverHideTheLinesPutIn() {
        let old = (1...170).map { "old \($0)" }.joined(separator: "\n")
        let shown = cappedDiff(lineDiff(removed: old, added: "evil()"))
        #expect(shown.cut)
        #expect(shown.lines.filter { $0.kind == .removed }.count == 80)
        #expect(shown.lines.contains(DiffLine(kind: .added, text: "evil()")))
        let small = cappedDiff(lineDiff(removed: "a", added: "b"))
        #expect(!small.cut && small.lines.count == 2)
    }

    @Test func aCutTextIsKnownAsCut() {
        #expect(wasClipped(clipForDisplay(String(repeating: "x", count: 4001))))
        #expect(!wasClipped(clipForDisplay("short")))
        #expect(!wasClipped(nil))
    }
}

@Suite struct AgeTests {
    @Test func agesAreNowMinutesHoursAndDays() {
        #expect(elapsedLabel(-5) == "now")
        #expect(elapsedLabel(59) == "now")
        #expect(elapsedLabel(60) == "1m")
        #expect(elapsedLabel(27 * 60 + 30) == "27m")
        #expect(elapsedLabel(3600) == "1h")
        #expect(elapsedLabel(5 * 3600 + 59 * 60) == "5h")
        #expect(elapsedLabel(49 * 3600) == "2d")
    }

    @Test func theAgeCountsFromTheStartOfThePresentState() throws {
        func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }
        func reduce(_ session: Session?, _ json: String, _ now: Date) throws -> Session {
            let decoded = try #require(ClaudePayload.decode(payload(json), requestID: UUID()))
            return try #require(Session.reduce(session, decoded, agent: .claude, pid: nil, terminal: TerminalInfo(), now: now))
        }
        var session = try reduce(nil, event("SessionStart"), at(100))
        #expect(session.stateSince == at(100))   // idle: since first seen
        session = try reduce(session, event("UserPromptSubmit"), at(200))
        session = try reduce(session, tool("Bash", #"{"command":"ls"}"#), at(250))
        #expect(session.stateSince == at(200))   // running: since the prompt, not since the last event
        session = try reduce(session, event("Stop"), at(300))
        #expect(session.stateSince == at(300))   // finished: since the end of the turn
        // First seen in the middle of a turn: no prompt was seen.
        #expect(try reduce(nil, tool("Bash", #"{"command":"ls"}"#), at(400)).stateSince == at(400))
    }

    @Test func tagsAndFirstLines() {
        #expect(Agent.allCases.map(\.tag) == ["Claude", "Codex", "Cursor", "OpenCode"])
        #expect(firstLine(of: "\n<system-note>\n  fix the bug  \nmore") == "fix the bug")
        #expect(firstLine(of: " \n") == nil)
    }
}

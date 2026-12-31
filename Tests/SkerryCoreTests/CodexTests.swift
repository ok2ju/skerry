import Foundation
import Testing
@testable import SkerryCore

// Fixtures in this file are written from the fields documented at https://learn.chatgpt.com/docs/hooks
// (read 2026-12-30). None was captured from a real Codex run.

/// A Codex hook payload with the documented common fields.
func codexEvent(_ name: String, _ extra: String = "", session: String = "thr_123") -> String {
    #"{"session_id":"\#(session)","transcript_path":null,"cwd":"/Users/me/projects/tools","hook_event_name":"\#(name)","model":"gpt-5.2-codex","permission_mode":"default"\#(extra)}"#
}

/// Feeds one Codex hook payload through the agent's decoder and the shared reducer.
func codexStep(_ session: Session?, _ json: String, id: UUID = UUID()) -> Session? {
    guard let decoded = Agent.codex.decode(payload(json), requestID: id) else { return session }
    return Session.reduce(session, decoded, agent: .codex, pid: 200,
                          terminal: TerminalInfo(bundleID: "com.example.term"), now: Date(timeIntervalSince1970: 0))
}

@Suite struct CodexPayloadTests {
    @Test func aTurnGoesThroughTheSharedReducer() {
        var session = codexStep(nil, codexEvent("SessionStart", #","source":"startup""#))
        #expect(session?.state == .idle)
        #expect(session?.agent == .codex)
        #expect(session?.displayTitle == "tools")   // Codex sends no title: the folder name stands in

        session = codexStep(session, codexEvent("UserPromptSubmit", #","turn_id":"t1","prompt":"rename the config loader""#))
        #expect(session?.state == .running)
        #expect(session?.lastPrompt == "rename the config loader")

        // Compaction in the middle of a turn sends SessionStart again; the turn keeps running.
        session = codexStep(session, codexEvent("SessionStart", #","source":"compact""#))
        #expect(session?.state == .running)

        session = codexStep(session, codexEvent("Stop", #","turn_id":"t1","stop_hook_active":false,"last_assistant_message":"Renamed in 4 files.""#))
        #expect(session?.state == .done)
        #expect(session?.lastReply == "Renamed in 4 files.")

        session = codexStep(session, codexEvent("UserPromptSubmit", #","turn_id":"t2","prompt":"now run the tests""#))
        session = codexStep(session, codexEvent("Interrupt", #","turn_id":"t2""#))
        #expect(session?.state == .idle)
    }

    @Test func stopWithoutALastMessageStillFinishesTheTurn() {
        let session = codexStep(nil, codexEvent("Stop", #","turn_id":"t1","stop_hook_active":false,"last_assistant_message":null"#))
        #expect(session?.state == .done)
        #expect(session?.lastReply == nil)
    }

    @Test func sessionEndRemovesTheSession() {
        // The example payload from the SessionEnd section of the hooks page.
        let documented = #"{"session_id":"thr_123","transcript_path":"/workspace/.codex/rollout.jsonl","cwd":"/workspace","hook_event_name":"SessionEnd","reason":"other"}"#
        let session = codexStep(nil, codexEvent("SessionStart", #","source":"startup""#))
        #expect(session != nil)
        #expect(codexStep(session, documented) == nil)
    }

    @Test func subagentEventsCountOnTheParentAndLeaveItsTurnAlone() {
        var session = codexStep(nil, codexEvent("UserPromptSubmit", #","turn_id":"t1","prompt":"go""#))
        session = codexStep(session, codexEvent("SubagentStart", #","turn_id":"t1","agent_id":"a1","agent_type":"explorer""#))
        #expect(session?.subagents == 1)
        session = codexStep(session, codexEvent("SubagentStop", #","turn_id":"t1","agent_id":"a1","agent_type":"explorer","agent_transcript_path":null,"stop_hook_active":false,"last_assistant_message":"done""#))
        #expect(session?.subagents == 0)
        #expect(session?.state == .running)
        #expect(session?.lastReply == nil)   // a subagent's last message is not the session's
    }

    func request(_ fields: String) -> ToolRequest? {
        let decoded = CodexPayload.decode(payload(codexEvent("PermissionRequest", #","turn_id":"t1",\#(fields)"#)), requestID: UUID())
        guard case .permissionRequested(_, let request)? = decoded?.event else { return nil }
        return request
    }

    @Test func cardsDescribeCodexToolsInTheUsersWords() {
        let bash = request(#""tool_name":"Bash","tool_input":{"command":"cargo test --workspace","description":"Needs network access to fetch crates"}"#)
        #expect(bash?.title == "Run command")
        #expect(bash?.detail == "cargo test --workspace")
        #expect(bash?.note == "Needs network access to fetch crates")

        let patch = request(#""tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\n*** Update File: src/config.rs\n@@\n-old\n+new\n*** End Patch"}"#)
        #expect(patch?.title == "Edit files")
        #expect(patch?.detail.hasPrefix("*** Begin Patch\n*** Update File: src/config.rs") == true)
        #expect(patch?.note == nil)
        #expect(patch?.removed == nil)   // the patch is shown as sent, not parsed

        let mcp = request(#""tool_name":"mcp__db__query","tool_input":{"sql":"select 1"}"#)
        #expect(mcp?.title == "mcp__db__query")
        #expect(mcp?.detail.contains(#""sql" : "select 1""#) == true)

        // A description that is null, as the page allows.
        #expect(request(#""tool_name":"Bash","tool_input":{"command":"ls","description":null}"#)?.note == nil)

        // Fields beside the command and the reason are listed, so none is approved unseen.
        let extra = request(#""tool_name":"Bash","tool_input":{"command":"ls","description":"List","workdir":"/tmp"}"#)
        #expect(extra?.otherInput?.contains(#""workdir" : "/tmp""#) == true)
        #expect(extra?.otherInput?.contains("command") == false)
        #expect(bash?.otherInput == nil)
        #expect(mcp?.otherInput == nil)
    }

    @Test func aVeryLongPatchIsClippedForDisplay() {
        let long = String(repeating: "x", count: 10_000)
        #expect(request(#""tool_name":"apply_patch","tool_input":{"command":"\#(long)"}"#)?.detail.count == 4002)
    }

    @Test func aSubagentRequestShowsOnTheParentWithItsType() {
        let id = UUID()
        let json = codexEvent("PermissionRequest", #","turn_id":"t1","agent_id":"a1","agent_type":"explorer","tool_name":"Bash","tool_input":{"command":"ls"}"#)
        let session = codexStep(nil, json, id: id)
        #expect(session?.state == .needsApproval)
        #expect(session?.pending.first?.id == id)
        #expect(session?.pending.first?.request.agentType == "explorer")
    }

    @Test func eventsSkerryDoesNotRegisterAndBrokenPayloadsAreIgnored() {
        for name in ["PostToolUse", "PreCompact", "PostCompact", "PreModelRequest", "PostModelRequest",
                     "Notification", "StopFailure"] {
            #expect(CodexPayload.decode(payload(codexEvent(name)), requestID: UUID()) == nil)
        }
        #expect(CodexPayload.decode(payload(#"{"hook_event_name":"Stop"}"#), requestID: UUID()) == nil)
        #expect(CodexPayload.decode(payload("[1,2]"), requestID: UUID()) == nil)
    }

    @Test func theSameSessionIDFromTwoAgentsIsTwoSessions() {
        let claude = step(nil, event("SessionStart"))
        let codex = codexStep(nil, codexEvent("SessionStart", #","source":"startup""#, session: "s1"))
        #expect(claude?.sessionID == codex?.sessionID)
        #expect(claude?.id == "claude:s1")
        #expect(codex?.id == "codex:s1")
    }
}

@Suite struct CodexPluginTests {
    @Test func hooksCoverTheRegisteredEventsAndOnlyTwoBlock() throws {
        let hooks = try #require(CodexPlugin.hooksDocument()["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop", "Interrupt",
                                    "SubagentStart", "SubagentStop", "SessionEnd"])
        for (event, groups) in hooks {
            #expect(groups.count == 1)
            #expect(groups.first?["matcher"] == nil)
            let hook = try #require((groups.first?["hooks"] as? [[String: Any]])?.first)
            #expect(hook["type"] as? String == "command")
            #expect(hook["command"] as? String == #""${PLUGIN_ROOT}/bin/skerry-hook" codex"#)
            // Codex's default timeout bounds the wait; SessionEnd and Interrupt accept at most 3 s.
            #expect(hook["timeout"] == nil)
            switch event {
            case "PermissionRequest":
                #expect(hook["async"] == nil)   // must block: it carries the decision
                #expect(hook["statusMessage"] as? String == "Waiting for your answer in Skerry")
            case "SessionEnd":
                #expect(hook["async"] == nil)   // Codex runs it synchronously whatever this says
            default:
                #expect(hook["async"] as? Bool == true)
            }
        }
    }

    /// The file contents are checked without writing them: the build sandbox refuses atomic writes.
    /// The shared write step is covered by ClaudePluginTests.writtenFilesParseAndTheHookIsExecutable.
    @Test func marketplaceAndPluginFilesFollowTheDocumentedLayout() throws {
        let files = Agent.codex.pluginFiles(version: "0.1.0")
        #expect(Set(files.keys) == [".agents/plugins/marketplace.json", "plugins/skerry/.codex-plugin/plugin.json",
                                    "plugins/skerry/hooks/hooks.json"])
        for object in files.values { #expect(JSONSerialization.isValidJSONObject(object)) }

        let market = try #require(files[".agents/plugins/marketplace.json"])
        #expect(market["name"] as? String == "skerry")
        let entry = try #require((market["plugins"] as? [[String: Any]])?.first)
        #expect(entry["name"] as? String == "skerry")
        // The path is relative to the marketplace root, starts with "./", and is where the plugin files go.
        #expect(entry["source"] as? [String: String] == ["source": "local", "path": "./plugins/skerry"])
        #expect(entry["policy"] as? [String: String] == ["installation": "AVAILABLE", "authentication": "ON_INSTALL"])
        #expect(entry["category"] as? String == "Productivity")

        let manifest = try #require(files["plugins/skerry/.codex-plugin/plugin.json"])
        #expect(manifest["name"] as? String == "skerry")
        #expect(manifest["version"] as? String == "0.1.0")
        #expect(manifest["hooks"] == nil)   // Codex finds hooks/hooks.json by default
        #expect(files["plugins/skerry/hooks/hooks.json"]?["hooks"] != nil)

        let marketplace = URL(fileURLWithPath: "/support").appending(path: Agent.codex.marketplaceFolder)
        #expect(Agent.codex.hookBinary(in: marketplace).path == "/support/codex-marketplace/plugins/skerry/bin/skerry-hook")
        #expect(Agent.claude.hookBinary(in: URL(fileURLWithPath: "/support/marketplace")).path == "/support/marketplace/plugins/skerry/bin/skerry-hook")
    }

    @Test func pluginListIsReadAsInstalledOnlyForAnEnabledSkerryEntry() {
        func listing(_ installed: String) -> String { #"{"installed":[\#(installed)],"available":[]}"# }
        let skerry = #"{"pluginId":"skerry@skerry","name":"skerry","marketplaceName":"skerry","version":"local","installed":true,"enabled":true}"#
        #expect(Agent.codex.pluginIsInstalled(listOutput: listing(skerry)))
        #expect(Agent.codex.pluginIsInstalled(listOutput: listing(#"{"name":"other","marketplaceName":"debug","enabled":true},"# + skerry)))
        // No "enabled" field: an entry in the installed array counts.
        #expect(Agent.codex.pluginIsInstalled(listOutput: listing(#"{"name":"skerry","marketplaceName":"skerry"}"#)))

        #expect(!Agent.codex.pluginIsInstalled(listOutput: listing(skerry.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#))))
        #expect(!Agent.codex.pluginIsInstalled(listOutput: listing(#"{"name":"skerry","marketplaceName":"someone-else","enabled":true}"#)))
        #expect(!Agent.codex.pluginIsInstalled(listOutput: listing("")))
        // Listed as available but not installed.
        #expect(!Agent.codex.pluginIsInstalled(listOutput: #"{"installed":[],"available":[\#(skerry)]}"#))
        #expect(!Agent.codex.pluginIsInstalled(listOutput: "error: not logged in"))
        #expect(!Agent.codex.pluginIsInstalled(listOutput: ""))
    }
}

@Suite struct AgentTests {
    @Test func theHookNamesItsAgentAndUnknownNamesAreRefused() throws {
        #expect(Agent(rawValue: "claude") == .claude)
        #expect(Agent(rawValue: "codex") == .codex)
        #expect(Agent(rawValue: "cursor") == .cursor)
        #expect(Agent(rawValue: "opencode") == .opencode)
        #expect(Agent(rawValue: "aider") == nil)   // the hook forwards nothing for a name it does not know
        #expect(Agent(rawValue: "") == nil)

        let input = Data(codexEvent("PermissionRequest", #","turn_id":"t1","tool_name":"Bash","tool_input":{"command":"ls"}"#).utf8)
        let line = try #require(Hook.envelopeLine(input: input, agent: .codex, pid: 7, terminal: terminal))
        #expect(line.wantsReply)
        let envelope = try JSONDecoder().decode(Envelope.self, from: line.data)
        #expect(envelope.agent == "codex")
        #expect(Hook.envelopeLine(input: Data(codexEvent("Stop").utf8), agent: .codex, pid: 7, terminal: terminal)?.wantsReply == false)
    }

    @Test func codexPermissionOutputMatchesTheDocumentedShape() {
        func text(_ decision: Decision) -> String? {
            Agent.codex.permissionOutput(decision).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(text(Decision(.allow)) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        #expect(text(Decision(.deny, message: "Denied from Skerry")) == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Denied from Skerry"},"hookEventName":"PermissionRequest"}}"#)
        #expect(text(Decision(.passthrough)) == nil)   // Codex then asks in the terminal
    }

    @Test func onlyTheAgentsOwnProcessCountsAsTheAgent() {
        #expect(Agent.claude.isAgentExecutable("/Users/me/.local/share/claude/versions/2.1.0"))
        #expect(Agent.claude.isAgentExecutable("/opt/homebrew/bin/node"))
        #expect(!Agent.claude.isAgentExecutable("/bin/zsh"))

        #expect(Agent.codex.isAgentExecutable("/Users/me/.local/bin/codex"))
        #expect(Agent.codex.isAgentExecutable("/opt/homebrew/lib/node_modules/@openai/codex/vendor/codex-aarch64-apple-darwin"))
        #expect(!Agent.codex.isAgentExecutable("/bin/sh"))
        #expect(!Agent.codex.isAgentExecutable("/opt/homebrew/bin/node"))
        // A folder called codex does not make its contents the agent.
        #expect(!Agent.codex.isAgentExecutable("/Users/me/.codex/plugins/cache/skerry/skerry/local/bin/skerry-hook"))
    }

    @Test func installAndRemovalRunTheDocumentedCommandsOnly() {
        let support = URL(fileURLWithPath: "/Users/me/Library/Application Support/Skerry")
        let claude = support.appending(path: Agent.claude.marketplaceFolder)
        #expect(Agent.claude.installCommands(marketplace: claude) == [
            ["plugin", "marketplace", "add", "/Users/me/Library/Application Support/Skerry/marketplace"],
            ["plugin", "install", "skerry@skerry", "--scope", "user"]])
        #expect(Agent.claude.removeCommands == [["plugin", "uninstall", "skerry@skerry"], ["plugin", "marketplace", "remove", "skerry"]])

        let codex = support.appending(path: Agent.codex.marketplaceFolder)
        #expect(Agent.codex.installCommands(marketplace: codex) == [
            ["plugin", "marketplace", "add", "/Users/me/Library/Application Support/Skerry/codex-marketplace"],
            ["plugin", "add", "skerry@skerry"]])
        #expect(Agent.codex.removeCommands == [["plugin", "remove", "skerry@skerry"], ["plugin", "marketplace", "remove", "skerry"]])
        for agent in Agent.allCases {
            #expect(agent.listCommand == ["plugin", "list", "--json"])
            #expect(agent.cliSearchPaths.allSatisfy { $0.hasSuffix("/\(agent.rawValue)") })
        }
        #expect(Agent.claude.pluginIsInstalled(listOutput: #"[{"id":"skerry@skerry"}]"#))
        #expect(!Agent.claude.pluginIsInstalled(listOutput: "[]"))
    }

    @Test func onlyCodexHoldsItsPromptWhileTheHookWaits() {
        #expect(!Agent.claude.promptWaitsForHook)
        #expect(Agent.codex.promptWaitsForHook)
    }
}

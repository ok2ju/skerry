import Foundation
import Testing
@testable import SkerryCore

// Fixtures in this file are written from the event schemas in https://opencode.ai/openapi.json and the fields of the
// `evaluate` permission hook at https://opencode.ai/docs/build/plugins/server/ (read 2026-12-30).
// None was captured from a real OpenCode run.

/// An OpenCode server event as the plugin forwards it: { id, created, type, location, data }.
func openCodeEvent(_ type: String, _ extra: String = "", session: String = "ses_123") -> String {
    #"{"id":"evt_1","created":1798600000000,"type":"\#(type)","location":{"directory":"/Users/me/projects/api"},"data":{"sessionID":"\#(session)"\#(extra)}}"#
}

/// The payload Skerry's plugin builds inside the `evaluate` permission hook.
func openCodeRequest(_ fields: String, session: String = "ses_123") -> String {
    #"{"type":"permission.evaluate","data":{"sessionID":"\#(session)","agent":"build",\#(fields)}}"#
}

/// Feeds one forwarded event through the agent's decoder and the shared reducer.
func openCodeStep(_ session: Session?, _ json: String, id: UUID = UUID()) -> Session? {
    guard let decoded = Agent.opencode.decode(payload(json), requestID: id) else { return session }
    return Session.reduce(session, decoded, agent: .opencode, pid: 300,
                          terminal: TerminalInfo(bundleID: "com.example.term"), now: Date(timeIntervalSince1970: 0))
}

@Suite struct OpenCodePayloadTests {
    @Test func aTurnGoesThroughTheSharedReducer() {
        var session = openCodeStep(nil, openCodeEvent("session.execution.started"))
        #expect(session?.state == .running)
        #expect(session?.id == "opencode:ses_123")
        #expect(session?.displayTitle == "api")   // no title is used; the event's location names the row
        #expect(session?.lastPrompt == nil)       // the events carry no prompt

        let request = UUID()
        session = openCodeStep(session, openCodeRequest(#""action":"shell","resources":["git push origin main"]"#), id: request)
        #expect(session?.state == .needsApproval)
        #expect(session?.pending.first?.request.title == "Run command")
        #expect(session?.pending.first?.request.detail == "git push origin main")
        session?.resolvePermission(id: request)

        session = openCodeStep(session, openCodeEvent("session.execution.succeeded"))
        #expect(session?.state == .done)
    }

    @Test func aTurnCanFailBeInterruptedOrLoseItsSession() {
        let running = openCodeStep(nil, openCodeEvent("session.execution.started"))
        #expect(openCodeStep(running, openCodeEvent("session.execution.failed", #","error":{"type":"provider"}"#))?.state == .failed)
        #expect(openCodeStep(running, openCodeEvent("session.execution.interrupted", #","reason":"user""#))?.state == .idle)
        #expect(openCodeStep(running, openCodeEvent("session.deleted")) == nil)
        #expect(openCodeStep(running, openCodeEvent("session.archived")) == nil)
    }

    @Test func cardsDescribeOpenCodeActionsInTheUsersWords() throws {
        func request(_ fields: String) throws -> ToolRequest {
            let decoded = try #require(Agent.opencode.decode(payload(openCodeRequest(fields)), requestID: UUID()))
            guard case .permissionRequested(_, let request) = decoded.event else { throw CancellationError() }
            return request
        }
        #expect(try request(#""action":"edit","resources":["src/app.ts"]"#).title == "Edit file")
        #expect(try request(#""action":"read","resources":[".env"]"#).title == "Read file")
        #expect(try request(#""action":"webfetch","resources":["https://example.com"]"#).title == "Fetch page")

        // The reason OpenCode gives is the card's note; several resources show one per line.
        let several = try request(#""action":"shell","resources":["npm test","npm run build"],"message":"Runs the checks""#)
        #expect(several.detail == "npm test\nnpm run build")
        #expect(several.note == "Runs the checks")
        #expect(several.otherInput == nil)
        // Metadata beside resources is listed under them, so it is not approved unseen.
        #expect(try request(#""action":"shell","resources":["ls"],"metadata":{"cwd":"/tmp"}"#).otherInput?.contains(#""cwd" : "/tmp""#) == true)

        // An action without a name of its own shows as OpenCode calls it, with its metadata when it lists no resources.
        let custom = try request(#""action":"deploy","resources":[],"metadata":{"target":"staging"}"#)
        #expect(custom.title == "deploy")
        #expect(custom.detail.contains(#""target" : "staging""#))
        // A request for a session Skerry has not seen yet still has no folder: the hook's own fields carry none.
        #expect(Agent.opencode.decode(payload(openCodeRequest(#""action":"shell","resources":["ls"]"#)), requestID: UUID())?.cwd == nil)
    }

    @Test func eventsSkerryDoesNotSubscribeToAndBrokenPayloadsAreIgnored() {
        for type in ["session.created", "session.idle", "session.renamed", "permission.asked", "permission.replied",
                     "session.text.delta"] {
            #expect(Agent.opencode.decode(payload(openCodeEvent(type)), requestID: UUID()) == nil)
        }
        #expect(Agent.opencode.decode(payload(#"{"type":"session.execution.started","data":{}}"#), requestID: UUID()) == nil)
        #expect(Agent.opencode.decode(payload(#"{"type":"session.execution.started"}"#), requestID: UUID()) == nil)
        // A payload in Claude Code's shape is not an OpenCode event.
        #expect(Agent.opencode.decode(payload(codexEvent("Stop")), requestID: UUID()) == nil)
    }
}

@Suite struct OpenCodePluginTests {
    private let hook = URL(fileURLWithPath: "/Users/me/Library/Application Support/Skerry/opencode/bin/skerry-hook")

    @Test func thePluginFileHoldsWhatTheSpecSays() {
        let source = OpenCodePlugin.source(hook: hook)
        // The documented V2 form and the two documented entry points.
        #expect(source.contains(#"import { Plugin } from "@opencode/plugin""#))
        #expect(source.contains("export default Plugin.define({"))
        #expect(source.contains(#"id: "skerry""#))
        #expect(source.contains("ctx.event.subscribe({ types: eventTypes, signal: stop.signal })"))
        #expect(source.contains(#"ctx.permission.hook("evaluate""#))
        // The hook is named by its full path, as a string, and started with an argument list.
        #expect(source.contains(#"const hook = "/Users/me/Library/Application Support/Skerry/opencode/bin/skerry-hook""#))
        #expect(source.contains(#"spawn(hook, ["opencode"], { stdio: ["pipe", "pipe", "ignore"] })"#))
        for type in OpenCodePlugin.eventTypes { #expect(source.contains("\"\(type)\"")) }
        #expect(OpenCodePlugin.eventTypes.count == 6)
        // Only a request that would ask the user goes to Skerry, under Skerry's own name, for at most ten minutes.
        #expect(source.contains(#"if (event.effect !== "ask") return"#))
        #expect(source.contains(#"send({ type: "permission.evaluate", data }, 600000)"#))
        // No shell, no leftover placeholder, and nothing subscribed that streams.
        for unwanted in ["shell: true", "exec(", "execSync", "__HOOK__", "__TYPES__", "__PERMISSION__", "__ANSWER_LIMIT_MS__",
                         "session.created", "delta"] {
            #expect(!source.contains(unwanted))
        }
        // No line of the file starts indented by the Swift source it was written in.
        #expect(source.hasPrefix("// Skerry's plugin for OpenCode."))
        #expect(source.hasSuffix("})\n"))
    }

    @Test func aPathWithAQuoteOrBackslashStaysOneString() {
        let odd = URL(fileURLWithPath: #"/Users/o"brien\x/skerry-hook"#)
        #expect(OpenCodePlugin.source(hook: odd).contains(#"const hook = "/Users/o\"brien\\x/skerry-hook""#))
    }

    @Test func onlyThePermissionPayloadWaitsAndTheAnswerIsWhatThePluginReads() throws {
        let ask = Data(openCodeRequest(#""action":"shell","resources":["ls"]"#).utf8)
        let line = try #require(Hook.envelopeLine(input: ask, agent: .opencode, pid: 300, terminal: terminal))
        #expect(line.wantsReply)
        #expect(line.plainOutput == nil)
        #expect(try JSONDecoder().decode(Envelope.self, from: line.data).agent == "opencode")
        let started = Data(openCodeEvent("session.execution.started").utf8)
        #expect(Hook.envelopeLine(input: started, agent: .opencode, pid: 300, terminal: terminal)?.wantsReply == false)

        func text(_ decision: Decision) -> String? {
            Agent.opencode.permissionOutput(decision).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(text(Decision(.allow)) == #"{"effect":"allow"}"#)
        #expect(text(Decision(.deny, message: "Denied from Skerry")) == #"{"effect":"deny","message":"Denied from Skerry"}"#)
        #expect(text(Decision(.passthrough)) == nil)   // OpenCode then asks in the terminal
        // Skerry not running: nothing is printed, so the plugin leaves the decision alone.
        #expect(Hook.run(input: ask, agent: .opencode, pid: 300, terminal: terminal, socketPath: "/nonexistent/skerry.sock") == nil)
    }
}

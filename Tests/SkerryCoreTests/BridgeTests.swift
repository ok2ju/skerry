import Foundation
import Testing
@testable import SkerryCore

/// Mutable state shared with server callbacks, which run on the server queue.
final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

let permissionInput = Data(#"{"hook_event_name":"PermissionRequest","session_id":"s1","tool_name":"Bash","tool_input":{"command":"ls"}}"#.utf8)
let stopInput = Data(#"{"hook_event_name":"Stop","session_id":"s1"}"#.utf8)
let terminal = TerminalInfo(bundleID: "com.example.term")

func line(_ input: Data) -> Data {
    Hook.envelopeLine(input: input, agent: .claude, pid: 42, terminal: terminal)!.data
}

func deadline(seconds: Double = 2) -> UInt64 {
    DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1_000_000_000)
}

/// A connected pair: the server adopts one end, the test plays the hook on the other.
/// These tests need no socket file, so they also run where binding one is not allowed.
func connect(to server: BridgeServer) -> Int32 {
    var fds: [Int32] = [0, 0]
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
    configure(fds[1])
    server.adopt(fds[0])
    return fds[1]
}

@Suite struct BridgeConnectionTests {
    let server = BridgeServer(socketPath: "/unused")

    func answering(_ decision: Decision) -> BridgeServer {
        server.onEnvelope = { [weak server] id, _ in server?.reply(id, decision) }
        return server
    }

    func roundTrip(_ fd: Int32) -> Decision? {
        BridgeClient.exchange(fd: fd, line: line(permissionInput), waitForReply: true, deadline: deadline())
            .flatMap { try? JSONDecoder().decode(Decision.self, from: $0) }
    }

    @Test func decisionReachesTheHook() {
        let fd = connect(to: answering(Decision(.deny, message: "no")))
        defer { close(fd) }
        #expect(roundTrip(fd) == Decision(.deny, message: "no"))
    }

    @Test func asyncEventDeliversEnvelopeThenCloses() {
        let envelope = Box<Envelope?>(nil)
        let closed = DispatchSemaphore(value: 0)
        server.onEnvelope = { _, received in envelope.value = received }
        server.onClose = { _ in closed.signal() }

        let fd = connect(to: server)
        #expect(BridgeClient.exchange(fd: fd, line: line(stopInput), waitForReply: false, deadline: deadline()) == nil)
        close(fd)
        #expect(closed.wait(timeout: .now() + 2) == .success)
        #expect(envelope.value?.agent == "claude")
        #expect(envelope.value?.pid == 42)
        #expect(envelope.value?.terminal == terminal)
        #expect(envelope.value?.payload["hook_event_name"]?.string == "Stop")
    }

    @Test func hookGetsNothingWhenTheAppGoesAwayWhileWaiting() {
        server.onEnvelope = { [weak server] _, _ in
            let server = server
            DispatchQueue.global().async { server?.stop() }   // the app quits with a card pending
        }
        let fd = connect(to: server)
        defer { close(fd) }
        #expect(roundTrip(fd) == nil)
    }

    @Test func cardIsWithdrawnWhenTheHookDiesWhileWaiting() {
        let received = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        server.onEnvelope = { _, _ in received.signal() }   // no reply: the user has not answered yet
        server.onClose = { _ in closed.signal() }

        let fd = connect(to: server)
        _ = BridgeClient.exchange(fd: fd, line: line(permissionInput), waitForReply: false, deadline: deadline())
        #expect(received.wait(timeout: .now() + 2) == .success)
        close(fd)   // Claude Code cancelled the hook
        #expect(closed.wait(timeout: .now() + 2) == .success)
    }

    @Test func stalledClientsDoNotDelayOthers() {
        let silent = connect(to: answering(Decision(.allow)))
        let halfLine = connect(to: server)
        _ = write(halfLine, #"{"v":1,"agent":"cl"#, 18)
        defer { close(silent); close(halfLine) }

        let fd = connect(to: server)
        defer { close(fd) }
        let started = Date()
        #expect(roundTrip(fd) == Decision(.allow))
        #expect(Date().timeIntervalSince(started) < 1)
    }

    @Test func oversizedLineClosesOnlyThatConnection() {
        let big = connect(to: answering(Decision(.allow)))
        defer { close(big) }
        let huge = Data(repeating: 0x61, count: bridgeMaxLineBytes + 70_000)   // no newline
        #expect(BridgeClient.exchange(fd: big, line: huge, waitForReply: true, deadline: deadline(seconds: 10)) == nil)

        let fd = connect(to: server)
        defer { close(fd) }
        #expect(roundTrip(fd) == Decision(.allow))
    }

    @Test func lineThatIsNotAnEnvelopeClosesTheConnection() {
        let delivered = Box(0)
        let closed = DispatchSemaphore(value: 0)
        server.onEnvelope = { _, _ in delivered.value += 1 }
        server.onClose = { _ in closed.signal() }

        let fd = connect(to: server)
        defer { close(fd) }
        #expect(BridgeClient.exchange(fd: fd, line: Data("{\"nope\":1}\n".utf8), waitForReply: true, deadline: deadline()) == nil)
        #expect(closed.wait(timeout: .now() + 2) == .success)
        #expect(delivered.value == 0)
    }

    @Test func hookRejectsInputThatIsNotJSONOrIsTooLarge() {
        #expect(Hook.envelopeLine(input: Data("not json".utf8), agent: .claude, pid: nil, terminal: terminal) == nil)
        #expect(Hook.envelopeLine(input: Data(count: hookMaxInputBytes + 1), agent: .claude, pid: nil, terminal: terminal) == nil)
        #expect(Hook.envelopeLine(input: stopInput, agent: .claude, pid: nil, terminal: terminal)?.wantsReply == false)
        #expect(Hook.envelopeLine(input: permissionInput, agent: .claude, pid: nil, terminal: terminal)?.wantsReply == true)
    }
}

func temporarySocketPath() -> String {
    URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "skerry-\(UUID().uuidString.prefix(8)).sock").path
}

func runHook(_ input: Data, _ path: String) -> String? {
    Hook.run(input: input, agent: .claude, pid: 42, terminal: terminal, socketPath: path)
        .map { String(decoding: $0, as: UTF8.self) }
}

func answeringServer(_ path: String, _ decision: Decision) throws -> BridgeServer {
    let server = BridgeServer(socketPath: path)
    server.onEnvelope = { [weak server] id, _ in server?.reply(id, decision) }
    try server.start()
    return server
}

/// End to end through a real socket file.
@Suite(.serialized) struct BridgeSocketFileTests {
    @Test func hookIsSilentAndFastWhenTheAppIsNotRunning() {
        let started = Date()
        #expect(runHook(permissionInput, temporarySocketPath()) == nil)
        #expect(Date().timeIntervalSince(started) < 0.5)
    }

    @Test func allowDenyAndPassthroughProduceTheExactHookOutput() throws {
        let path = temporarySocketPath()
        var server = try answeringServer(path, Decision(.allow))
        #expect(runHook(permissionInput, path) == #"{"hookSpecificOutput":{"decision":{"behavior":"allow"},"hookEventName":"PermissionRequest"}}"#)
        server.stop()

        server = try answeringServer(path, Decision(.deny, message: "Denied from Skerry"))
        #expect(runHook(permissionInput, path) == #"{"hookSpecificOutput":{"decision":{"behavior":"deny","message":"Denied from Skerry"},"hookEventName":"PermissionRequest"}}"#)
        server.stop()

        server = try answeringServer(path, Decision(.passthrough))
        #expect(runHook(permissionInput, path) == nil)
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))   // stop removes the socket file
    }

    @Test func secondServerRefusesToStartAndStaleSocketIsReplaced() throws {
        let path = temporarySocketPath()
        let first = try answeringServer(path, Decision(.allow))
        #expect(throws: BridgeError.alreadyRunning) { try BridgeServer(socketPath: path).start() }
        first.stop()

        // A socket file with no listener behind it, as a crash leaves it.
        let stale = makeSocket()
        _ = withSockaddr(unixAddress(path)!) { bind(stale, $0, $1) }
        close(stale)
        #expect(FileManager.default.fileExists(atPath: path))
        let second = try answeringServer(path, Decision(.allow))
        defer { second.stop() }
        #expect(runHook(permissionInput, path) != nil)
    }

    @Test func socketPathLongerThanTheSystemLimitIsRejected() {
        let path = "/tmp/" + String(repeating: "x", count: 200)
        #expect(throws: BridgeError.pathTooLong) { try BridgeServer(socketPath: path).start() }
        #expect(runHook(permissionInput, path) == nil)
    }
}

@Suite struct ClaudePluginTests {
    @Test func hooksCoverEveryEventAndOnlyThePermissionHookBlocks() throws {
        let hooks = try #require(ClaudePlugin.hooksDocument()["hooks"] as? [String: [[String: Any]]])
        #expect(Set(hooks.keys) == Set(ClaudePlugin.asyncEvents + ["PermissionRequest"]))
        for (event, groups) in hooks {
            let hook = try #require((groups.first?["hooks"] as? [[String: Any]])?.first)
            #expect(hook["command"] as? String == #""${CLAUDE_PLUGIN_ROOT}/bin/skerry-hook" claude"#)
            if event == "PermissionRequest" {
                #expect(hook["async"] == nil)   // must block: it carries the decision
                #expect(hook["timeout"] as? Int == 86_400)
            } else {
                #expect(hook["async"] as? Bool == true)
            }
        }
        #expect(hooks["Notification"]?.first?["matcher"] as? String == "elicitation_dialog|agent_needs_input")
    }

    @Test func writtenFilesParseAndTheHookIsExecutable() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "skerry-plugin-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let binary = root.appending(path: "fake-hook")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        let marketplace = root.appending(path: "marketplace")

        try Agent.claude.writePlugin(marketplace: marketplace, hookBinary: binary, version: "0.1.0")
        try Agent.claude.writePlugin(marketplace: marketplace, hookBinary: binary, version: "0.1.0")   // repeatable

        func object(_ path: String) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: Data(contentsOf: marketplace.appending(path: path))) as! [String: Any]
        }
        let market = try object(".claude-plugin/marketplace.json")
        #expect(market["name"] as? String == "skerry")
        #expect(((market["plugins"] as? [[String: Any]])?.first?["source"] as? String) == "./plugins/skerry")
        #expect(try object("plugins/skerry/.claude-plugin/plugin.json")["version"] as? String == "0.1.0")
        #expect(try object("plugins/skerry/hooks/hooks.json")["hooks"] != nil)

        let installed = Agent.claude.hookBinary(in: marketplace)
        #expect(FileManager.default.isExecutableFile(atPath: installed.path))
        #expect(FileManager.default.contentsEqual(atPath: installed.path, andPath: binary.path))
    }
}

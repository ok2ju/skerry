import AppKit
import SwiftUI
import SkerryCore

/// `Skerry --snapshot <folder>` draws the island with sample sessions into PNG files and exits.
/// It needs no display, so the look can be checked from a build sandbox or in CI.
/// The events go through the same decoding and state code as real ones.
@MainActor
enum Snapshot {
    static func run(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for notch in [true, false] {
            // No stored settings: the drawings do not depend on the user's choices, and none is overwritten.
            let model = AppModel(defaults: nil)
            model.quietWhenWatching = false   // the sample terminal may really be the frontmost app
            model.metrics.hasNotch = notch
            model.metrics.notchWidth = notch ? 185 : 0
            model.metrics.topInset = notch ? 32 : 24
            let suffix = notch ? "" : "-no-notch"

            send(model, "a", "UserPromptSubmit", #""session_title":"Fix login redirect","prompt":"<system-note>\nthe login page loops after sign-in, find out why""#)
            send(model, "b", "UserPromptSubmit", #""prompt":"add tests for the tokenizer""#, cwd: "/Users/me/projects/parser")
            // A Codex session goes through the Codex decoder and shares the list.
            send(model, "d", "UserPromptSubmit", #""turn_id":"t1","prompt":"rename the config loader""#,
                 cwd: "/Users/me/projects/tools", agent: .codex)
            write("1-collapsed-running\(suffix)", model, folder)

            send(model, "b", "Stop", #""last_assistant_message":"Added 12 tests; all pass.""#, cwd: "/Users/me/projects/parser")
            write("2-collapsed-finished-note\(suffix)", model, folder)

            model.open()
            write("3-open\(suffix)", model, folder)

            send(model, "a", "PermissionRequest", #""tool_name":"Bash","tool_input":{"command":"npm test -- --watch=false auth/redirect.test.ts","description":"Run the redirect tests","timeout":120000}"#)
            write("4-open-approve-command\(suffix)", model, folder)

            // One card per drawing: two make the list taller than its limit, so it scrolls, and a scrolling list is drawn empty here.
            send(model, "a", "SessionEnd", #""reason":"exit""#)

            send(model, "c", "PermissionRequest", #""agent_id":"x1","agent_type":"Explore","tool_name":"Edit","tool_input":{"file_path":"/Users/me/projects/demo/src/auth/redirect.ts","old_string":"  return next(url)\n}","new_string":"  if (seen.has(url)) return home()\n  seen.add(url)\n  return next(url)\n}"}"#)
            write("5-open-approve-edit\(suffix)", model, folder)
        }
    }

    private static func send(_ model: AppModel, _ session: String, _ event: String, _ fields: String,
                             cwd: String = "/Users/me/projects/demo", agent: Agent = .claude) {
        let json = #"{"hook_event_name":"\#(event)","session_id":"\#(session)","cwd":"\#(cwd)",\#(fields)}"#
        guard let payload = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else {
            print("bad sample event: \(json)")
            return
        }
        model.receive(UUID(), Envelope(agent: agent.rawValue, pid: nil,
                                       terminal: TerminalInfo(bundleID: "com.mitchellh.ghostty", tty: "/dev/ttys003"),
                                       payload: payload))
    }

    private static func write(_ name: String, _ model: AppModel, _ folder: URL) {
        // The tan fill stands in for a menu bar and wallpaper, so the island's outline is visible.
        let view = IslandRoot(model: model, onSize: { _ in })
            .frame(width: 560)
            .padding(.bottom, 14)
            .background(Color(red: 0.78, green: 0.72, blue: 0.64))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            print("could not render \(name)")
            return
        }
        do {
            try data.write(to: folder.appending(path: "\(name).png"))
            print("\(name).png \(image.width)x\(image.height)")
        } catch {
            print("could not write \(name): \(error.localizedDescription)")
        }
    }
}

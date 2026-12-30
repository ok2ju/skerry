import Foundation

/// Checks and parsing for jump-back. Values come from a hook's environment or from tmux output and end up as
/// arguments to other tools, so each is validated before use.
public enum TerminalTarget {
    /// A tmux pane id such as `%26`.
    public static func isTmuxPane(_ value: String) -> Bool {
        value.hasPrefix("%") && value.count > 1 && value.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A terminal device such as `/dev/ttys003`.
    public static func isDevicePath(_ value: String) -> Bool {
        value.hasPrefix("/dev/") && value.count > 5
            && value.dropFirst(5).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The tty of the tmux client used most recently, from
    /// `tmux list-clients -F '#{client_activity} #{client_tty}'`. Nil when no client is attached.
    public static func mostRecentTmuxClient(_ listing: String) -> String? {
        listing.split(whereSeparator: \.isNewline)
            .compactMap { line -> (activity: Int, tty: String)? in
                let parts = line.split(separator: " ", maxSplits: 1)
                guard parts.count == 2, let activity = Int(parts[0]), isDevicePath(String(parts[1])) else { return nil }
                return (activity, String(parts[1]))
            }
            .max { $0.activity < $1.activity }?.tty
    }

    /// Constant AppleScript for one terminal whose scripting dictionary addresses a tab by its tty.
    public struct TabScript: Sendable {
        /// Shows the tab whose tty is the script's one argument. Fails when no tab has it.
        public let focus: [String]
        /// Answers the tty of the tab the user sees.
        public let front: [String]
    }

    /// Keyed by bundle identifier. A terminal that is not here gets the app-level jump and is never treated as watched.
    /// No script creates a window or a tab, and none contains anything that came from a hook.
    public static let tabScripts: [String: TabScript] = [
        // Ghostty.sdef 1.4.0: `focus`, `tty` of a terminal, `front window`, `selected tab`, `focused terminal`.
        "com.mitchellh.ghostty": TabScript(
            focus: ["tell application id \"com.mitchellh.ghostty\" to focus (first terminal whose tty is (item 1 of argv))"],
            front: ["tell application id \"com.mitchellh.ghostty\" to return tty of focused terminal of selected tab of front window"]),
        // iTerm2 scripting documentation: `tty` of a session; `select` on a session, a tab, and a window.
        "com.googlecode.iterm2": TabScript(
            focus: ["tell application id \"com.googlecode.iterm2\"",
                    "repeat with aWindow in windows",
                    "repeat with aTab in tabs of aWindow",
                    "repeat with aSession in sessions of aTab",
                    "if tty of aSession is (item 1 of argv) then",
                    "tell aSession to select",
                    "tell aTab to select",
                    "tell aWindow to select",
                    "return",
                    "end if",
                    "end repeat",
                    "end repeat",
                    "end repeat",
                    "error \"no session has this tty\"",
                    "end tell"],
            front: ["tell application id \"com.googlecode.iterm2\" to return tty of current session of current window"]),
        // Terminal.sdef: `tty` and `selected` of a tab, `frontmost` and `selected tab` of a window.
        "com.apple.Terminal": TabScript(
            focus: ["tell application id \"com.apple.Terminal\"",
                    "repeat with aWindow in windows",
                    "repeat with aTab in tabs of aWindow",
                    "if tty of aTab is (item 1 of argv) then",
                    "set selected of aTab to true",
                    "set frontmost of aWindow to true",
                    "return",
                    "end if",
                    "end repeat",
                    "end repeat",
                    "error \"no tab has this tty\"",
                    "end tell"],
            front: ["tell application id \"com.apple.Terminal\" to return tty of selected tab of front window"]),
    ]

    /// Arguments for `/usr/bin/osascript`: the script one line per `-e`, inside a 3 s timeout, then the tty.
    /// The tty travels as an argument, never inside the script text.
    public static func osascriptArguments(_ script: [String], tty: String? = nil) -> [String] {
        (["on run argv", "with timeout of 3 seconds"] + script + ["end timeout", "end run"]).flatMap { ["-e", $0] }
            + [tty].compactMap { $0 }
    }

    /// The ttys of the tmux clients that show a pane, from
    /// `tmux display-message -p -t <pane> '#{pane_active} #{window_active_clients_list}'`.
    /// Empty when the pane is not the active one in its window, when no client views that window,
    /// or when the answer has another form.
    public static func tmuxClientsShowingPane(_ answer: String) -> [String] {
        let parts = answer.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0] == "1" else { return [] }
        return parts[1].split { $0 == "," || $0 == " " }.map(String.init).filter(isDevicePath)
    }

    /// True only when the terminal's answer names a front tab that is one of `ttys`.
    public static func isFrontTab(_ answer: String, among ttys: [String]) -> Bool {
        let front = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return isDevicePath(front) && ttys.contains(front)
    }
}

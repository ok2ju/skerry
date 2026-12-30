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
}

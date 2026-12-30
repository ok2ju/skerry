import Foundation

/// A version of Skerry: one to three whole numbers separated by periods, compared number by number.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    /// The version of this build. This is the only place the number is written: `Skerry --version` prints it,
    /// and `scripts/release.sh` takes it from there for Info.plist, the archive name, and the cask.
    public static let current = AppVersion(parts: [0, 1, 0])

    /// Always three numbers; a missing part is zero, so "1.0" equals "1.0.0".
    private let parts: [Int]

    private init(parts: [Int]) {
        self.parts = parts
    }

    /// Reads "0.1.0" or a release tag such as "v0.1.0". Anything else (a suffix, a fourth part, a sign) is not a version.
    public init?(_ text: String) {
        let fields = (text.hasPrefix("v") ? text.dropFirst() : Substring(text))
            .split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { return nil }
        var numbers: [Int] = []
        for field in fields {
            // `Int` alone would accept a sign; it returns nil when the number does not fit.
            guard !field.isEmpty, field.allSatisfy({ "0"..."9" ~= $0 }), let number = Int(field) else { return nil }
            numbers.append(number)
        }
        parts = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (left: AppVersion, right: AppVersion) -> Bool {
        left.parts.lexicographicallyPrecedes(right.parts)
    }
}

/// The on-request update check: one question to GitHub, and what its answer means. The request itself is made by the app.
public enum UpdateCheck {
    /// GitHub's "Get the latest release": the most recent release that is neither a draft nor a prerelease.
    public static let latestRelease = URL(string: "https://api.github.com/repos/ok2ju/skerry/releases/latest")!
    /// Where a person reads about and downloads the latest release. Fixed here, never taken from an answer.
    public static let releasePage = URL(string: "https://github.com/ok2ju/skerry/releases/latest")!
    /// The headers GitHub's REST API asks for. No credentials.
    public static let headers = [
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "Skerry/\(AppVersion.current)",
    ]
    /// A release description is a few kilobytes. A larger answer is not read.
    static let largestAnswer = 1_000_000

    public enum Outcome: Equatable, Sendable {
        case upToDate
        case available(AppVersion)
        /// No connection, a status other than 200, or an answer that does not name a version.
        case failed
    }

    /// Reads the answer to the latest-release request. Only `tag_name` is used.
    public static func outcome(status: Int, body: Data, current: AppVersion = .current) -> Outcome {
        guard status == 200, body.count <= largestAnswer,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let latest = AppVersion(tag) else { return .failed }
        return latest > current ? .available(latest) : .upToDate
    }

    /// The one line shown next to the button.
    public static func message(_ outcome: Outcome, current: AppVersion = .current) -> String {
        switch outcome {
        case .upToDate: return "Skerry \(current) is up to date."
        case .available(let latest):
            return "Skerry \(latest) is available. Update it the way you installed it: with Homebrew, or from the release page."
        case .failed: return "Could not check for updates."
        }
    }
}

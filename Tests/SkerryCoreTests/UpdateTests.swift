import Foundation
import Testing
@testable import SkerryCore

// The release answers below hold the fields GitHub documents for "Get the latest release"
// (https://docs.github.com/en/rest/releases/releases, read 2026-12-30). None was fetched from a real release.

@Suite struct AppVersionTests {
    @Test func readsPlainVersionsAndReleaseTags() {
        #expect(AppVersion("0.1.0")?.description == "0.1.0")
        #expect(AppVersion("v2.10.3")?.description == "2.10.3")
        #expect(AppVersion("1.2")?.description == "1.2.0")   // missing parts are zero
        #expect(AppVersion("7")?.description == "7.0.0")
    }

    @Test func refusesTextThatIsNotAVersion() {
        for text in ["", "v", "1.", ".1", "1..2", "1.2.3.4", "1.0.0-beta", "1.0.0 ", "-1.0.0", "+1.0", "1.x.0", "V1.0.0",
                     "vv1.0.0", "latest", "１.0.0", "99999999999999999999.0.0"] {
            #expect(AppVersion(text) == nil, "\(text) was read as a version")
        }
    }

    @Test func comparesByNumberNotByText() throws {
        func version(_ text: String) throws -> AppVersion { try #require(AppVersion(text)) }
        #expect(try version("0.10.0") > version("0.9.0"))
        #expect(try version("1.0.0") > version("0.99.99"))
        #expect(try version("0.1.1") > version("0.1.0"))
        #expect(try version("1.0") == version("1.0.0"))
        #expect(try version("v1.2.3") == version("1.2.3"))
        #expect(try !(version("1.2.3") < version("1.2.3")))
    }

    /// The release script refuses a build whose `--version` is not three numbers; Apple requires that form.
    @Test func theVersionOfThisBuildIsThreeNumbers() {
        let text = AppVersion.current.description
        #expect(text.split(separator: ".").count == 3)
        #expect(AppVersion(text) == AppVersion.current)
    }
}

@Suite struct UpdateCheckTests {
    private let current = AppVersion("0.1.0")!

    private func outcome(_ json: String, status: Int = 200) -> UpdateCheck.Outcome {
        UpdateCheck.outcome(status: status, body: Data(json.utf8), current: current)
    }

    @Test func aNewerReleaseIsAvailable() {
        let answer = #"{"tag_name":"v0.2.0","html_url":"https://github.com/ok2ju/skerry/releases/tag/v0.2.0","draft":false,"prerelease":false}"#
        #expect(outcome(answer) == .available(AppVersion("0.2.0")!))
    }

    @Test func theSameOrAnOlderReleaseMeansUpToDate() {
        #expect(outcome(#"{"tag_name":"v0.1.0"}"#) == .upToDate)
        #expect(outcome(#"{"tag_name":"v0.0.9"}"#) == .upToDate)   // a build from source, ahead of the last release
    }

    @Test func everythingElseIsAFailedCheck() {
        #expect(outcome(#"{"tag_name":"v0.2.0"}"#, status: 404) == .failed)   // no release yet
        #expect(outcome(#"{"tag_name":"v0.2.0"}"#, status: 403) == .failed)   // rate limit
        #expect(outcome("") == .failed)
        #expect(outcome("<html>") == .failed)
        #expect(outcome("[]") == .failed)
        #expect(outcome(#"{"message":"Not Found"}"#) == .failed)
        #expect(outcome(#"{"tag_name":42}"#) == .failed)
        #expect(outcome(#"{"tag_name":"nightly"}"#) == .failed)
        #expect(outcome(#"{"tag_name":"v0.2.0-beta"}"#) == .failed)
        let oversized = #"{"tag_name":"v0.2.0","body":""# + String(repeating: "x", count: UpdateCheck.largestAnswer) + #""}"#
        #expect(outcome(oversized) == .failed)
    }

    @Test func theRequestGoesToGitHubWithoutCredentials() {
        #expect(UpdateCheck.latestRelease.absoluteString == "https://api.github.com/repos/ok2ju/skerry/releases/latest")
        #expect(UpdateCheck.releasePage.absoluteString == "https://github.com/ok2ju/skerry/releases/latest")
        #expect(UpdateCheck.headers["Accept"] == "application/vnd.github+json")
        #expect(UpdateCheck.headers["User-Agent"] == "Skerry/\(AppVersion.current)")
        #expect(UpdateCheck.headers.keys.allSatisfy { $0.lowercased() != "authorization" && $0.lowercased() != "cookie" })
    }

    @Test func eachOutcomeHasOneLine() {
        #expect(UpdateCheck.message(.upToDate, current: current) == "Skerry 0.1.0 is up to date.")
        #expect(UpdateCheck.message(.available(AppVersion("0.2.0")!), current: current).hasPrefix("Skerry 0.2.0 is available."))
        #expect(UpdateCheck.message(.failed, current: current) == "Could not check for updates.")
    }
}

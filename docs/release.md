# Releasing Skerry

How to turn the source into a signed, notarized `Skerry.app`, publish it as a GitHub release, and offer it through your own Homebrew tap. The reasons behind each step are in [spec.md](spec.md), section 4.12.

## What has been run, and what has not

This guide was written without an Apple Developer identity, a notarization credential, a tap repository, or a published release. Read it with that in mind.

| Step | State |
|---|---|
| `scripts/release.sh bundle <folder>` | Run in the build sandbox, against binaries built with `swiftc` (one architecture, and a universal pair joined with `lipo`). `plutil -lint` accepts the `Info.plist`. |
| `scripts/release.sh sign -` (ad-hoc) | Run. `codesign --verify --strict` accepts the bundle; the hardened runtime flag and the one entitlement are in the signature. |
| `scripts/release.sh package` | Run. Without a stapled ticket it makes the archive and leaves the cask alone. The archive unpacks to a bundle whose signature still verifies. |
| `scripts/release.sh notarize`, and the cask-writing part of `package` | Run only with stand-ins for `xcrun` and `spctl` that do nothing and succeed, to check the script's own flow. |
| `scripts/release.sh build` | Never run: `swift build` does not work in the build sandbox. |
| Signing with a Developer ID identity | Never run. |
| `notarytool`, `stapler staple`, `spctl` for real | Never run. |
| Launching the bundled app | Never done. Only `Skerry --version` and `Skerry --snapshot` were run from inside the bundle. |
| The GitHub release, the tap repository, every `brew` command | Never run. `ruby -c Casks/skerry.rb` is the only check the cask has had. |
| "Check for updates" against a real release | Never run. |

Expect to fix something the first time. Section 9 of the spec lists the open points by number.

## Prerequisites

- A Mac with macOS 14 or later, Swift 6, and the Command Line Tools. On the machine this was written on (Command Line Tools 27.2) `codesign`, `notarytool`, `stapler`, `lipo`, `ditto`, and `plutil` all come without Xcode; check yours with `xcrun --find notarytool`.
- Membership of the Apple Developer Program, and a **Developer ID Application** certificate with its private key in your keychain. Apple: "To distribute a product independently, use a Developer ID Application code-signing identity." List what you have with `security find-identity -p codesigning -v`; the name in quotes is the identity.
- An app-specific password for your Apple ID (https://support.apple.com/en-us/HT204397), for the notary service.
- The GitHub CLI (`gh`), signed in, if you want to create the release from the terminal.
- Homebrew, to test the cask.

## One-time setup

1. Store the notary credentials in your keychain under a profile name of your choice, here `skerry-notary`. Leave `--password` out: `notarytool` then asks for the app-specific password at a secure prompt, so it never appears in a command or a file.

   ```sh
   xcrun notarytool store-credentials skerry-notary --apple-id <your Apple ID> --team-id <your team ID>
   ```

2. Create the tap repository on GitHub. For the short form `brew tap ok2ju/tap` to work it must be named `homebrew-tap`: Homebrew maps `user/name` to the repository `user/homebrew-name`. It needs one folder, `Casks`.

Nothing else is stored anywhere. `scripts/release.sh` takes the identity's name and the profile's name as arguments and never sees the key or the password.

## A release, step by step

1. Set the version. It is written in one place, `AppVersion.current` in `Sources/SkerryCore/Update.swift`. Use three numbers. Then test and commit:

   ```sh
   swift test
   git commit -am "chore: release 0.2.0"
   ```

2. Build, bundle, sign, notarize, and package:

   ```sh
   scripts/release.sh all "Developer ID Application: Your Name (TEAMID)" skerry-notary
   ```

   This runs five steps and stops at the first failure: `build` (release binaries for `arm64` and `x86_64`, joined into `dist/bin`), `bundle` (`dist/Skerry.app`), `sign`, `notarize` (uploads, waits for Apple, staples the ticket to the bundle), `package` (`dist/Skerry-<version>.zip`, and the version and SHA-256 written into `Casks/skerry.rb`). Each step can also be run alone; `scripts/release.sh` without arguments lists them.

   If Apple refuses the submission, `notarytool` prints the submission's id and its status, and the script stops at `stapler staple`. Ask for the reasons with:

   ```sh
   xcrun notarytool log <submission id> --keychain-profile skerry-notary
   ```

   If `build` fails (it has never been run, see above), build the two binaries your own way and continue from `scripts/release.sh bundle <folder>`, where the folder holds `Skerry` and `skerry-hook`.

3. Check the result before publishing anything.

   ```sh
   codesign --verify --strict --verbose=2 dist/Skerry.app
   codesign -d --verbose=2 --entitlements - dist/Skerry.app     # Authority: Developer ID Application; flags: runtime; one entitlement
   lipo -archs dist/Skerry.app/Contents/MacOS/Skerry            # x86_64 arm64
   xcrun stapler validate dist/Skerry.app
   spctl --assess --type execute --verbose=2 dist/Skerry.app    # Gatekeeper's verdict on running the app
   git diff Casks/skerry.rb                                     # the new version and a 64-character checksum
   ```

   Then try the app itself: unpack `dist/Skerry-<version>.zip` somewhere, open `Skerry.app`, and go through this list, none of which has been done yet:

   - The app starts with no Dock icon, and the island looks as it does under `swift run Skerry`.
   - "Hook binary present and current" is green in Doctor, and a session's events arrive.
   - A click on a session in Ghostty, iTerm2, or Terminal.app brings up the macOS question "Skerry wants access to control …" with the sentence from `Info.plist`, and after "OK" the tab comes to the front. If the question never appears and the Doctor log shows a failed tab step, the Apple events entitlement or the usage description is not taking effect (spec, section 9).
   - "Check for updates" answers (it says "Could not check for updates." until the first release exists).

4. Commit the cask, tag, and push. The tag must be `v` followed by the version, because the cask's `url` and the update check both expect it.

   ```sh
   git commit -am "chore: cask for 0.2.0"
   git tag v0.2.0
   git push origin main v0.2.0
   ```

5. Publish the GitHub release with the archive attached. `--verify-tag` makes `gh` stop if the tag is not on GitHub.

   ```sh
   gh release create v0.2.0 dist/Skerry-0.2.0.zip --verify-tag --title "Skerry 0.2.0" --notes "What changed."
   ```

   Do not mark it as a prerelease or leave it as a draft: the update check asks GitHub for the latest release, which leaves both out. On the release page, copy the link of the archive and compare it with the `url` line of the cask (with the version filled in). They must be the same address.

6. Publish the cask: copy `Casks/skerry.rb` from this repository to `Casks/skerry.rb` in your tap repository, commit, and push.

## Check the cask

On a Mac where Skerry is not installed:

```sh
brew tap ok2ju/tap
brew audit --cask --online ok2ju/tap/skerry
brew install ok2ju/tap/skerry
brew uninstall --zap skerry
```

- The full name `ok2ju/tap/skerry` matters. Homebrew: "Non-official taps require explicit trust by default", "Tapping a repository does not grant whole-tap trust", and "Install a fully qualified item to trust only that item." Homebrew's pages show this for formulae; that a cask behaves the same is assumed here.
- After the install, `Skerry.app` is in `/Applications` and opens without a Gatekeeper warning.
- After `brew uninstall --zap`, these are gone: the app, `~/Library/Application Support/Skerry`, `~/.config/opencode/plugins/skerry.js`, and `~/Library/Preferences/io.github.ok2ju.skerry.plist`. If macOS left anything else under the bundle identifier (`brew generate-zap skerry` looks for such files), add it to the `zap` stanza.
- The cask's caveats tell users to click "Remove everything" in Skerry's settings before uninstalling. Homebrew cannot remove the plugins that Claude Code and Codex recorded, nor lines added to `~/.cursor/hooks.json`.

## How users install and update

```sh
brew tap ok2ju/tap
brew install ok2ju/tap/skerry
brew upgrade skerry
```

Skerry does not update itself. "Check for updates" in its settings window asks GitHub for the latest release when it is clicked, says whether a newer version exists, and links to the release page. It downloads and installs nothing.

# Releasing Skerry

How to publish a version of Skerry so that it installs with Homebrew. Skerry is installed in two ways only: with Homebrew, or built from source. Homebrew builds it from source too, on the user's Mac, so there is nothing to sign, notarize, or upload. The reasons are in [spec.md](spec.md), section 4.12.

## What has been run, and what has not

This guide was written without a tap repository, a tag, or a published release, in a sandbox where `brew` cannot build or install. Read it with that in mind.

| Step | State |
|---|---|
| `ruby -c Formula/skerry.rb` | Run. The syntax is accepted. |
| `brew style`, `brew audit` | Never run. |
| `brew install`, with or without `--HEAD` | Never run. Whether `swift build` works inside Homebrew's build sandbox is not known. |
| `brew services start skerry` | Never run. Skerry has only been started with `swift run Skerry`. |
| The tag, the GitHub release, the tap repository | Do not exist yet. |
| "Check for updates" against a real release | Never run. |

Expect to fix something the first time. Section 9 of the spec lists the open points by number (55 to 66).

## Prerequisites

- A Mac with macOS 14 or later, Swift 6, and the Command Line Tools. Xcode is not needed.
- Homebrew.
- The GitHub CLI (`gh`), signed in, if you want to create the release from the terminal.

No Apple Developer Program membership, no certificate, and no password are needed.

## Try the formula before anything is published

Homebrew does not install a formula from a file path, so the formula has to be in a tap. `brew tap-new` makes a local one:

```sh
brew tap-new ok2ju/tap
cp Formula/skerry.rb "$(brew --repository ok2ju/tap)/Formula/skerry.rb"
brew style ok2ju/tap
brew audit --formula --strict ok2ju/tap/skerry
brew install --HEAD ok2ju/tap/skerry
brew test skerry
```

`--HEAD` builds the `main` branch from GitHub, so push what you want to try first. Then start it and look:

```sh
skerry --version
brew services start skerry
```

Check that the island appears with no Dock icon, that Doctor shows the hook as present and current, that a Claude Code session shows up, and that a click on a row still reaches the terminal tab (macOS may ask for permission to control the terminal). Log out and in: Skerry should be back.

## One-time setup

Create the tap repository on GitHub. For the short form `brew tap ok2ju/tap` to work it must be named `homebrew-tap`: Homebrew maps `user/name` to the repository `user/homebrew-name`. It needs one folder, `Formula`. The local tap from the step above can be pushed there:

```sh
cd "$(brew --repository ok2ju/tap)"
git remote add origin https://github.com/ok2ju/homebrew-tap
git push -u origin main
```

## A release, step by step

1. Set the version. It is written in one place, `AppVersion.current` in `Sources/SkerryCore/Update.swift`. Use three numbers. Then test and commit:

   ```sh
   swift test
   git commit -am "chore: release 0.2.0"
   ```

2. Tag the commit and push both:

   ```sh
   git tag v0.2.0
   git push origin main v0.2.0
   ```

3. Publish a GitHub release for the tag. The update check asks GitHub for the latest release, and a tag alone is not a release. Do not mark it as a prerelease or leave it as a draft: "latest" leaves both out.

   ```sh
   gh release create v0.2.0 --verify-tag --title "Skerry 0.2.0" --notes "What changed."
   ```

4. Take the checksum of the tag's source archive:

   ```sh
   curl -L https://github.com/ok2ju/skerry/archive/refs/tags/v0.2.0.tar.gz | shasum -a 256
   ```

5. Write the version and the checksum into `Formula/skerry.rb`. At the first release, add these two lines under `homepage`, and take out the comment at the top that says there is no `url` yet. At later releases, change them:

   ```ruby
   url "https://github.com/ok2ju/skerry/archive/refs/tags/v0.2.0.tar.gz"
   sha256 "<the checksum from step 4>"
   ```

   Commit the change here, then copy the file to the tap, commit, and push:

   ```sh
   cp Formula/skerry.rb "$(brew --repository ok2ju/tap)/Formula/skerry.rb"
   cd "$(brew --repository ok2ju/tap)" && git commit -am "skerry 0.2.0" && git push
   ```

6. Check it as a user would:

   ```sh
   brew update
   brew audit --formula --strict --online ok2ju/tap/skerry
   brew upgrade skerry        # or: brew install ok2ju/tap/skerry
   brew services restart skerry
   skerry --version
   ```

   In Skerry's settings, "Check for updates" should say the version is up to date.

If GitHub ever changes how it packs source archives, the checksum of an old tag's archive changes with it (GitHub promises six months' notice). `brew install` then fails with a checksum mismatch; repeat steps 4 and 5 for the current version.

## How users install and update

```sh
brew tap ok2ju/tap
brew install ok2ju/tap/skerry
brew services start skerry
```

- The full name `ok2ju/tap/skerry` matters. Homebrew: "Non-official taps require explicit trust by default", and "Installing a fully qualified formula or cask name trusts only that item."
- Before the first release there is no stable version: `brew install --HEAD ok2ju/tap/skerry`.
- The build needs Swift 6, which comes with the Command Line Tools (`xcode-select --install`).
- `brew services start skerry` starts Skerry now and at each login. `skerry` in a terminal runs it until the terminal closes.
- Update: `brew upgrade skerry`, then `brew services restart skerry`.

Skerry does not update itself. "Check for updates" in its settings window asks GitHub for the latest release when it is clicked, says whether a newer version exists, and links to the release page. It downloads and installs nothing.

## How users uninstall

1. In Skerry's settings, click "Remove everything". That removes the plugins from Claude Code and Codex, the OpenCode plugin file, and Skerry's folder. Homebrew cannot do this.
2. `brew services stop skerry`
3. `brew uninstall skerry`

Lines added to `~/.cursor/hooks.json` are the user's to delete. Skerry's settings stay in the macOS user defaults.

# Homebrew cask for Skerry. The owner copies this file to Casks/skerry.rb in their tap repository (docs/release.md).
#
# `version` and `sha256` are written by `scripts/release.sh package` after notarization.
# Until the first release there is no archive, so `sha256` holds a marker, not a checksum,
# and the cask cannot be installed.
cask "skerry" do
  version "0.1.0"
  sha256 "not-released-yet"

  url "https://github.com/ok2ju/skerry/releases/download/v#{version}/Skerry-#{version}.zip"
  name "Skerry"
  desc "Notch display for local AI coding agent sessions"
  homepage "https://github.com/ok2ju/skerry"

  depends_on macos: :sonoma

  app "Skerry.app"

  uninstall quit: "io.github.ok2ju.skerry"

  # Everything Skerry itself writes (docs/spec.md, section 4.1), and its settings.
  zap trash: [
    "~/.config/opencode/plugins/skerry.js",
    "~/Library/Application Support/Skerry",
    "~/Library/Preferences/io.github.ok2ju.skerry.plist",
  ]

  caveats <<~EOS
    Before you uninstall Skerry, open its settings and click "Remove everything".
    That removes the Skerry plugins from Claude Code and Codex with their own
    command-line tools. Homebrew cannot do this: `brew uninstall` removes the app
    only, and `brew uninstall --zap` also removes Skerry's own files and settings.

    If you added Skerry's lines to ~/.cursor/hooks.json, delete them yourself.
  EOS
end

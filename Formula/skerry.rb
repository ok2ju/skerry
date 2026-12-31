# Homebrew formula for Skerry. The owner copies this file to Formula/skerry.rb in their tap
# repository (docs/release.md). It builds Skerry from source on the user's Mac, so nothing is
# signed or notarized (docs/spec.md, section 4.12).
#
# `url` and `sha256` are changed by hand at each release (docs/release.md).
class Skerry < Formula
  desc "Notch display for local AI coding agent sessions"
  homepage "https://github.com/ok2ju/skerry"
  url "https://github.com/ok2ju/skerry/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "8b68fbf10e74f952d21d4338881b9da0f0980d02a94836485783d6d99c10155f"
  license "MIT"
  head "https://github.com/ok2ju/skerry.git", branch: "main"

  depends_on macos: :sonoma

  def install
    # SwiftPM's own sandbox cannot start inside Homebrew's build sandbox.
    system "swift", "build", "--disable-sandbox", *std_swift_args
    # Side by side: Skerry copies the hook that sits next to it into each agent's plugin.
    bin.install ".build/release/Skerry" => "skerry"
    bin.install ".build/release/skerry-hook"
  end

  def caveats
    <<~EOS
      Start Skerry now and at every login:
        brew services start skerry
      Or run it once, in the foreground:
        skerry

      Before you uninstall Skerry, open its settings and click "Remove everything".
      That removes the Skerry plugins from Claude Code and Codex with their own
      command-line tools, and the files Skerry created. Homebrew cannot do this:
      it removes the two programs only. Then run `brew services stop skerry`.

      If you added Skerry's lines to ~/.cursor/hooks.json, delete them yourself.
    EOS
  end

  service do
    run opt_bin/"skerry"
    # launchd throttles a job that names no type, and the island is something the user looks at.
    process_type :interactive
    # No keep_alive: "Quit" in Skerry's menu must stay quit.
  end

  test do
    assert_match(/\A\d+\.\d+\.\d+\n\z/, shell_output("#{bin}/skerry --version"))
  end
end

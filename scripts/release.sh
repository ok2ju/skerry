#!/bin/bash
# Builds, bundles, signs, notarizes, and packages Skerry.app.
# docs/release.md is the guide to a release; docs/spec.md, section 4.12, gives the reasons.
#
# This script holds no secret and reads none, and it never queries the keychain. The signing identity and the
# notarytool keychain profile are named by the person who runs it; codesign and notarytool use them.
set -euo pipefail
cd "$(dirname "$0")/.."

dist=dist
app="$dist/Skerry.app"
cask=Casks/skerry.rb
tools=(Skerry skerry-hook)

usage() {
  cat >&2 <<'EOF'
usage: scripts/release.sh <step>

  all "<identity>" <profile>   every step below, in order
  build                        release binaries for arm64 and x86_64, joined into dist/bin
  bundle [<folder>]            dist/Skerry.app from the Skerry and skerry-hook binaries in <folder> (default: dist/bin)
  sign "<identity>"            sign the hook, then the bundle, with the hardened runtime
  notarize <profile>           send the bundle to Apple's notary service, wait, staple the ticket, check it
  package                      dist/Skerry-<version>.zip and its SHA-256; for a stapled bundle, also Casks/skerry.rb

<identity>  the name of a "Developer ID Application" identity in your keychain,
            or - for an ad-hoc signature (local checks only; it cannot be notarized)
<profile>   the name you gave to: xcrun notarytool store-credentials <profile>
EOF
  exit 64
}

die() {
  echo "release.sh: $*" >&2
  exit 1
}

need_app() {
  [ -d "$app" ] || die "$app does not exist; run the bundle step first"
}

build() {
  local arch tool out
  rm -rf "$dist/bin"
  # One build per architecture needs only the Command Line Tools.
  for arch in arm64 x86_64; do
    swift build -c release --triple "$arch-apple-macosx"
    out="$(swift build -c release --triple "$arch-apple-macosx" --show-bin-path)"
    mkdir -p "$dist/bin/$arch"
    for tool in "${tools[@]}"; do
      # Copied out before the next build: the two architectures may share one output folder.
      cp "$out/$tool" "$dist/bin/$arch/$tool"
      [ "$(lipo -archs "$dist/bin/$arch/$tool")" = "$arch" ] || die "$out/$tool is not an $arch binary"
    done
  done
  for tool in "${tools[@]}"; do
    lipo -create "$dist/bin/arm64/$tool" "$dist/bin/x86_64/$tool" -output "$dist/bin/$tool"
  done
  echo "built $dist/bin ($(lipo -archs "$dist/bin/Skerry"))"
}

bundle() {
  local bin="${1:-$dist/bin}" plist="$app/Contents/Info.plist" tool version
  for tool in "${tools[@]}"; do
    [ -f "$bin/$tool" ] && [ -x "$bin/$tool" ] || die "$bin/$tool is missing or not executable"
  done
  # The binary is the one source of the version (AppVersion.current).
  version="$("$bin/Skerry" --version)"
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "$bin/Skerry --version printed '$version', not three numbers"

  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  for tool in "${tools[@]}"; do
    cp "$bin/$tool" "$app/Contents/MacOS/$tool"
  done
  cp scripts/Info.plist "$plist"
  plutil -insert CFBundleShortVersionString -string "$version" "$plist"
  plutil -insert CFBundleVersion -string "$version" "$plist"
  plutil -lint "$plist"
  echo "bundled $app, version $version ($(lipo -archs "$app/Contents/MacOS/Skerry"))"
}

sign() {
  local identity="${1:-}" stamp=--timestamp id
  [ -n "$identity" ] || usage
  need_app
  # An ad-hoc signature has no certificate, so there is nothing for Apple's timestamp server to stamp.
  if [ "$identity" = "-" ]; then stamp=--timestamp=none; fi
  id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
  # Inside out, never --deep: the hook first, with its own identifier and no entitlements, then the bundle.
  codesign --force --sign "$identity" "$stamp" --options runtime -i "$id.hook" "$app/Contents/MacOS/skerry-hook"
  codesign --force --sign "$identity" "$stamp" --options runtime --entitlements scripts/Skerry.entitlements "$app"
  codesign --verify --strict --verbose=2 "$app"
}

notarize() {
  local profile="${1:-}" upload="$dist/Skerry-notarize.zip"
  [ -n "$profile" ] || usage
  need_app
  # The notary service takes an archive, not a bundle.
  rm -f "$upload"
  ditto -c -k --keepParent "$app" "$upload"
  xcrun notarytool submit "$upload" --keychain-profile "$profile" --wait
  rm -f "$upload"
  # A ticket cannot be stapled to a ZIP, so it goes onto the bundle; the package step makes the ZIP afterwards.
  # This is the gate: stapling fails when the notary service did not accept the submission.
  xcrun stapler staple "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute --verbose=2 "$app"
}

package() {
  local version id zip sum
  need_app
  version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
  id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
  grep -q "\"$id\"" "$cask" || die "$cask does not name the bundle identifier $id"
  zip="$dist/Skerry-$version.zip"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  sum="$(shasum -a 256 "$zip" | cut -d ' ' -f 1)"
  echo "$zip"
  echo "sha256 $sum"
  if xcrun stapler validate "$app" > /dev/null 2>&1; then
    sed -i '' -E "s/^  version \".*\"$/  version \"$version\"/; s/^  sha256 \".*\"$/  sha256 \"$sum\"/" "$cask"
    grep -q "^  version \"$version\"$" "$cask" && grep -q "^  sha256 \"$sum\"$" "$cask" ||
      die "could not write the version and the checksum into $cask"
    ruby -c "$cask" > /dev/null
    echo "wrote version $version and the checksum into $cask"
  else
    echo "NOT FOR RELEASE: $app has no stapled notarization ticket. $cask was left unchanged."
  fi
}

case "${1:-}" in
  build) build ;;
  bundle) bundle "${2:-}" ;;
  sign) sign "${2:-}" ;;
  notarize) notarize "${2:-}" ;;
  package) package ;;
  all)
    [ $# -eq 3 ] || usage
    build
    bundle
    sign "$2"
    notarize "$3"
    package
    ;;
  *) usage ;;
esac

#!/bin/bash
# SoundMaxxing in one go: paste this in Terminal.
#
#   curl -fsSL https://raw.githubusercontent.com/therealjosemaria/SoundMaxxing/main/install.sh | bash
#
# It downloads the latest SoundMaxxing (one app for Apple silicon and Intel Macs, from this repository's
# releases), puts it in Applications and in the Dock, opens it, and offers lip sync for video. Nothing to
# build and no developer tools. Running it again updates SoundMaxxing.
#
# SOUNDMAXXING_BUILD=1 builds it from source instead (it gets Apple's free command line tools if they're
# missing); that's also what happens if the download isn't available. SOUNDMAXXING_NO_DOCK=1 leaves the
# Dock alone; SOUNDMAXXING_NO_LIPSYNC=1 skips the lip-sync question.
set -euo pipefail

REPO="therealjosemaria/SoundMaxxing"
APP="/Applications/SoundMaxxing.app"
SUPPORT="$HOME/Library/Application Support/SoundMaxxing"
step() { printf '\n\033[1m%s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31m%s\033[0m\n' "$*" >&2; exit 1; }

# macOS 14.2 or later.
IFS=. read -r major minor _ <<< "$(sw_vers -productVersion).0"
if (( major < 14 || (major == 14 && minor < 2) )); then
  fail "SoundMaxxing needs macOS 14.2 or later (this Mac has $(sw_vers -productVersion))."
fi
[[ -w /Applications ]] || fail "SoundMaxxing goes in /Applications, which this account can't change. Run this from an administrator account."

quit_running() {
  pkill -x SoundMaxxing 2>/dev/null || true
  for _ in {1..50}; do pgrep -x SoundMaxxing >/dev/null || break; sleep 0.1; done  # let it hand back the sound
}

# The ready-made app from the latest release. Files curl downloads aren't marked as coming from the
# internet, so macOS opens it straight away.
install_release() {
  local work ok=1
  work=$(mktemp -d)
  if curl -fsSL "https://github.com/$REPO/releases/latest/download/SoundMaxxing.zip" -o "$work/SoundMaxxing.zip" \
    && ditto -x -k "$work/SoundMaxxing.zip" "$work" \
    && codesign --verify --deep --strict "$work/SoundMaxxing.app" 2>/dev/null; then
    quit_running
    rm -rf "$APP"
    ditto "$work/SoundMaxxing.app" "$APP" && ok=0
  fi
  rm -rf "$work"
  [[ $ok == 0 ]] && rm -rf "$SUPPORT/source"  # left by an earlier install that built from source
  return $ok
}

# From source, for this Mac only.
build_from_source() {
  if ! xcode-select -p >/dev/null 2>&1; then
    step "Getting Apple's command line tools. Click Install in the window that opens; this waits for it."
    xcode-select --install >/dev/null 2>&1 || true
    until xcode-select -p >/dev/null 2>&1; do sleep 5; done
  fi
  local source="$SUPPORT/source"
  step "Downloading the source..."
  rm -rf "$source"
  mkdir -p "$source"
  curl -fsSL "https://github.com/$REPO/archive/refs/heads/main.tar.gz" | tar -xz -C "$source" --strip-components 1
  step "Building it for this Mac (a minute or two)..."
  (cd "$source" && SOUNDMAXXING_ARCHS="$(uname -m)" ./build.sh > build.log 2>&1) || {
    tail -20 "$source/build.log" >&2
    fail "The build didn't finish. The full log is in $source/build.log"
  }
  quit_running
  rm -rf "$APP"
  ditto "$source/build/SoundMaxxing.app" "$APP"
}

requirement() { codesign -d -r- "$APP" 2>/dev/null | sed -n 's/^.*designated => //p'; }  # ad-hoc: "# designated => cdhash ..."
before=$( [[ -d "$APP" ]] && requirement || true)
if [[ -n "${SOUNDMAXXING_BUILD:-}" ]]; then
  build_from_source
else
  step "Downloading SoundMaxxing..."
  install_release || { echo "The download didn't work, so it builds SoundMaxxing here instead."; build_from_source; }
fi
# macOS ties permissions to the app it approved (for a download like this one, that exact copy). When the
# new copy doesn't match, clearing the old answers makes sure macOS asks again rather than keeping a
# stale one.
if [[ -n "$before" && "$before" != "$(requirement)" ]]; then
  tccutil reset All io.github.therealjosemaria.SoundMaxxing >/dev/null 2>&1 || true
fi
open "$APP"

# In the Dock, once.
if [[ -z "${SOUNDMAXXING_NO_DOCK:-}" ]] && ! defaults read com.apple.dock persistent-apps 2>/dev/null | grep -q "SoundMaxxing.app"; then
  defaults write com.apple.dock persistent-apps -array-add \
    '<dict><key>tile-data</key><dict><key>file-data</key><dict><key>_CFURLString</key><string>/Applications/SoundMaxxing.app</string><key>_CFURLStringType</key><integer>0</integer></dict></dict></dict>'
  # Not twice: drop it from the Dock's recent apps (it was just running there).
  /usr/bin/python3 - <<'PY' 2>/dev/null || true
import plistlib, subprocess
dock = plistlib.loads(subprocess.run(["defaults", "export", "com.apple.dock", "-"], capture_output=True, check=True).stdout)
recent = dock.get("recent-apps", [])
kept = [app for app in recent if "SoundMaxxing.app" not in str(app.get("tile-data", {}).get("file-data", {}).get("_CFURLString", ""))]
if len(kept) != len(recent):
    dock["recent-apps"] = kept
    subprocess.run(["defaults", "import", "com.apple.dock", "-"], input=plistlib.dumps(dock), check=True)
PY
  killall Dock 2>/dev/null || true
fi

# Lip sync for video: a small audio driver (macOS asks for the Mac's password once). Offered when there's
# someone to answer; SOUNDMAXXING_NO_LIPSYNC=1 skips it.
DRIVER=/Library/Audio/Plug-Ins/HAL/SoundMaxxing.driver
BUNDLED="$APP/Contents/Library/LipSync/SoundMaxxing.driver"
if [[ -z "${SOUNDMAXXING_NO_LIPSYNC:-}" ]] && { true < /dev/tty; } 2>/dev/null; then
  question=""
  if [[ ! -d "$DRIVER" ]]; then
    question="Add lip sync for video? It adds a small audio driver and asks for your Mac password once. [Y/n] "
  elif ! cmp -s "$DRIVER/Contents/MacOS/SoundMaxxingDriver" "$BUNDLED/Contents/MacOS/SoundMaxxingDriver"; then
    question="Update the lip-sync driver too? It asks for your Mac password once. [Y/n] "
  fi
  if [[ -n "$question" ]]; then
    printf '\n%s' "$question"
    read -r answer < /dev/tty || answer=n
    if [[ ! "$answer" =~ ^[Nn] ]]; then
      "$APP/Contents/MacOS/SoundMaxxing" lipsync install \
        || echo "Skipped. Turn it on later in the panel: Options > Lip Sync for Video."
    fi
  fi
fi

step "SoundMaxxing is installed."
echo "It's in your Applications folder and the Dock; its panel opens from the menu bar."
echo "macOS asks for sound recording and Bluetooth: click Allow."

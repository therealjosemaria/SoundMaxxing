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
step() { printf '%s\n' "$*"; }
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
  step "Downloading SoundMaxxing…"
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
driver_version() { /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$1/Contents/Info.plist" 2>/dev/null; }  # bumped when it changes
if [[ -z "${SOUNDMAXXING_NO_LIPSYNC:-}" ]] && { true < /dev/tty; } 2>/dev/null; then
  question=""
  if [[ ! -d "$DRIVER" ]]; then
    question="Add lip sync for video? It asks for your Mac password once. [Y/n] "
  elif [[ "$(driver_version "$DRIVER")" != "$(driver_version "$BUNDLED")" ]]; then
    question="Update lip sync for video? It asks for your Mac password once. [Y/n] "
  fi
  if [[ -n "$question" ]]; then
    printf '%s' "$question"
    read -r answer < /dev/tty || answer=n
    if [[ ! "$answer" =~ ^[Nn] ]]; then
      "$APP/Contents/MacOS/SoundMaxxing" lipsync install >/dev/null 2>&1 \
        || echo "Lip sync wasn't added. It's in the panel too: Options > Lip Sync for Video."
    fi
  fi
fi

# Done: one line, and where it is as a picture in terminals that can show one (iTerm2, WezTerm, VS Code,
# kitty, Ghostty; not macOS's Terminal). Its panel has opened under its menu bar icon by now.
printf '\033[1m✓ SoundMaxxing is ready, in your menu bar.\033[0m\n'
kind=""
case "${TERM_PROGRAM:-}" in iTerm.app|WezTerm|vscode) kind=inline ;; ghostty) kind=kitty ;; esac
[[ -n "${KITTY_WINDOW_ID:-}" ]] && kind=kitty
[[ -n "${TMUX:-}" ]] && kind=""
if [[ -n "$kind" ]] && picture=$(curl -fsSL "https://raw.githubusercontent.com/$REPO/main/docs/images/menu-bar.png" | base64 | tr -d '\n') \
  && [[ -n "$picture" ]]; then
  if [[ "$kind" == inline ]]; then
    printf '\033]1337;File=inline=1;width=320px;preserveAspectRatio=1:%s\a\n' "$picture"
  else
    first=1
    while [[ -n "$picture" ]]; do
      chunk=${picture:0:4096}; picture=${picture:4096}
      more=1; [[ -n "$picture" ]] || more=0
      if [[ -n "$first" ]]; then printf '\033_Ga=T,f=100,m=%s;%s\033\\' "$more" "$chunk"; first=""
      else printf '\033_Gm=%s;%s\033\\' "$more" "$chunk"; fi
    done
    printf '\n'
  fi
fi

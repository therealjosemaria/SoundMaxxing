#!/bin/bash
# SoundMaxxing in one go: paste this in Terminal.
#
#   curl -fsSL https://raw.githubusercontent.com/therealjosemaria/SoundMaxxing/main/install.sh | bash
#
# It gets Apple's free command line tools if they're missing (a window asks you to install them),
# downloads SoundMaxxing, builds it for this Mac, puts it in Applications and in the Dock, and opens it.
# Running it again updates SoundMaxxing. SOUNDMAXXING_NO_DOCK=1 leaves the Dock alone.
set -euo pipefail

REPO="therealjosemaria/SoundMaxxing"
SOURCE="$HOME/Library/Application Support/SoundMaxxing/source"
step() { printf '\n\033[1m%s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31m%s\033[0m\n' "$*" >&2; exit 1; }

# macOS 14.2 or later.
IFS=. read -r major minor _ <<< "$(sw_vers -productVersion).0"
if (( major < 14 || (major == 14 && minor < 2) )); then
  fail "SoundMaxxing needs macOS 14.2 or later (this Mac has $(sw_vers -productVersion))."
fi

# Apple's command line tools (Swift, to build it).
if ! xcode-select -p >/dev/null 2>&1; then
  step "Getting Apple's command line tools. Click Install in the window that opens; this waits for it."
  xcode-select --install >/dev/null 2>&1 || true
  until xcode-select -p >/dev/null 2>&1; do sleep 5; done
fi

step "Downloading SoundMaxxing..."
rm -rf "$SOURCE"
mkdir -p "$SOURCE"
curl -fsSL "https://github.com/$REPO/archive/refs/heads/main.tar.gz" | tar -xz -C "$SOURCE" --strip-components 1

step "Building it for this Mac (a minute or two)..."
cd "$SOURCE"
SOUNDMAXXING_ARCHS="$(uname -m)" ./build.sh install > "$SOURCE/build.log" 2>&1 || {
  tail -20 "$SOURCE/build.log" >&2
  fail "The build didn't finish. The full log is in $SOURCE/build.log"
}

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

step "SoundMaxxing is installed."
echo "It's in your Applications folder and the Dock; its panel opens from the menu bar."
echo "macOS asks once for sound recording and Bluetooth: click Allow."

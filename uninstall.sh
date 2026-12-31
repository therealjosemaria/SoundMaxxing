#!/bin/bash
# Removes SoundMaxxing: paste this in Terminal.
#
#   curl -fsSL https://raw.githubusercontent.com/therealjosemaria/SoundMaxxing/main/uninstall.sh | bash
#
# Quits it (your Mac's sound goes back to normal), then removes the app (to the Trash), its lip-sync
# driver (macOS asks for the password), its Dock icon, login item, settings, permissions and the source
# install.sh downloaded.
# The same as Options > Uninstall SoundMaxxing… in its panel.
set -uo pipefail

APP="/Applications/SoundMaxxing.app"
ID="io.github.therealjosemaria.SoundMaxxing"

if [[ -x "$APP/Contents/MacOS/SoundMaxxing" ]]; then
  "$APP/Contents/MacOS/SoundMaxxing" uninstall
else
  # The app is already gone: clean up what it left.
  pkill -x SoundMaxxing 2>/dev/null
  defaults delete "$ID" >/dev/null 2>&1
  defaults delete local.speakersync.SpeakerSync >/dev/null 2>&1  # its earlier name
  tccutil reset All "$ID" >/dev/null 2>&1
  rm -rf "$HOME/Library/Application Support/SoundMaxxing"
  if [[ -d /Library/Audio/Plug-Ins/HAL/SoundMaxxing.driver ]]; then
    echo "Removing the lip-sync driver: type your Mac password."
    sudo rm -rf /Library/Audio/Plug-Ins/HAL/SoundMaxxing.driver < /dev/tty && sudo killall coreaudiod < /dev/tty
  fi
  /usr/bin/python3 - <<'PY' 2>/dev/null && killall Dock 2>/dev/null
import plistlib, subprocess
dock = plistlib.loads(subprocess.run(["defaults", "export", "com.apple.dock", "-"], capture_output=True, check=True).stdout)
changed = False
for key in ("persistent-apps", "recent-apps"):
    apps = dock.get(key, [])
    kept = [a for a in apps if "SoundMaxxing.app" not in str(a.get("tile-data", {}).get("file-data", {}).get("_CFURLString", ""))]
    if len(kept) != len(apps):
        dock[key] = kept
        changed = True
if changed:
    subprocess.run(["defaults", "import", "com.apple.dock", "-"], input=plistlib.dumps(dock), check=True)
raise SystemExit(0 if changed else 1)
PY
  echo "SoundMaxxing is uninstalled."
fi

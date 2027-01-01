#!/usr/bin/env bash
# Builds "SoundMaxxing.app" into ./build (Apple silicon + Intel).
# usage: ./build.sh            build only
#        ./build.sh install    build, copy to /Applications and start it
#        ./build.sh release    the download install.sh uses: Apple silicon and Intel, ad-hoc signed (no
#                              certificate, so no name or email inside), zipped to build/SoundMaxxing.zip,
#                              with its line numbers for crash reports in build/SoundMaxxing.dSYM.zip
# Or install it in one go with install.sh (see the README).
#
# With full Xcode and an "Apple Development" signing identity, it also builds the Control Center
# switch (macOS 26+) and signs with that identity. Otherwise (and always for a release) the app is
# ad-hoc signed without it. SOUNDMAXXING_SIGN=- forces ad-hoc signing.
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-}"
if [[ "$MODE" == "release" ]]; then
  unset SOUNDMAXXING_ARCHS
  export SOUNDMAXXING_SIGN=-
fi

APP="build/SoundMaxxing.app"
BIN="$APP/Contents/MacOS/SoundMaxxing"
MIN_MACOS=13.0
XCODE_DEV=/Applications/Xcode.app/Contents/Developer

command -v swiftc >/dev/null || { echo "Swift is missing. Install it with: xcode-select --install" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/player.html "$APP/Contents/Resources/player.html"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# SOUNDMAXXING_ARCHS="arm64" builds for one kind of Mac only (faster; install.sh does that).
ARCHS=(${SOUNDMAXXING_ARCHS:-arm64 x86_64})
for arch in "${ARCHS[@]}"; do
  echo "Compiling for $arch..."
  rm -rf "build/obj/SoundMaxxing-$arch.dSYM"
  swiftc -O -g -debug-prefix-map "$PWD=." -file-compilation-dir . -no-serialize-debugging-options -swift-version 5 -target "$arch-apple-macos$MIN_MACOS" \
    -o "build/obj/SoundMaxxing-$arch" Sources/SoundMaxxing/*.swift
done
lipo -create -output "$BIN" "${ARCHS[@]/#/build/obj/SoundMaxxing-}"
# The line numbers for crash reports stay out of the app, in build/SoundMaxxing.dSYM (attached to each
# release). The app keeps its functions' names, so a crash report still says where it crashed.
rm -rf build/SoundMaxxing.dSYM
mkdir -p build/SoundMaxxing.dSYM/Contents/Resources/DWARF
cp "build/obj/SoundMaxxing-${ARCHS[0]}.dSYM/Contents/Info.plist" build/SoundMaxxing.dSYM/Contents/
DWARF=()
for arch in "${ARCHS[@]}"; do DWARF+=("build/obj/SoundMaxxing-$arch.dSYM/Contents/Resources/DWARF/SoundMaxxing-$arch"); done
lipo -create -output build/SoundMaxxing.dSYM/Contents/Resources/DWARF/SoundMaxxing "${DWARF[@]}"
strip -S "$BIN"

# The lip-sync output (Driver/), carried inside the app; it installs it when lip sync is turned on.
SOUNDMAXXING_ARCHS="${ARCHS[*]}" Driver/build.sh
mkdir -p "$APP/Contents/Library/LipSync"
cp -R build/SoundMaxxing.driver "$APP/Contents/Library/LipSync/"

# Optional Control Center switch.
IDENTITY=""
if [[ "${SOUNDMAXXING_SIGN:-}" != "-" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
TEAM=""
if [[ -n "$IDENTITY" ]]; then
  # The team ID isn't in the identity's name; sign a scratch file to read it.
  cp /usr/bin/true build/obj/team-probe
  if codesign --force --sign "$IDENTITY" build/obj/team-probe 2>/dev/null; then
    TEAM=$(codesign -dv build/obj/team-probe 2>&1 | awk -F= '/TeamIdentifier/ {print $2}')
  fi
fi
if [[ -d "$XCODE_DEV" && -n "$TEAM" && "$TEAM" != "not set" ]] && command -v xcodegen >/dev/null; then
  echo "Building the Control Center switch (team $TEAM)..."
  mkdir -p build/xcode
  xcodegen generate --quiet --spec project.yml --project .
  DEVELOPER_DIR="$XCODE_DEV" xcodebuild -quiet -project SoundMaxxingControl.xcodeproj \
    -target SoundMaxxingControl -configuration Release \
    DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_IDENTITY="$IDENTITY" SYMROOT="$PWD/build/xcode/products" build
  mkdir -p "$APP/Contents/PlugIns"
  cp -R build/xcode/products/Release/SoundMaxxingControl.appex "$APP/Contents/PlugIns/"
  codesign --force --sign "$IDENTITY" "$APP"
else
  echo "Skipping the Control Center switch (needs Xcode, XcodeGen and an Apple Development certificate)."
  codesign --force --sign - "$APP"
fi
echo "Built $APP"

if [[ "$MODE" == "release" ]]; then
  codesign --verify --deep --strict "$APP"
  rm -f build/SoundMaxxing.zip
  ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl "$APP" build/SoundMaxxing.zip  # no Mac-only extras
  echo "Built build/SoundMaxxing.zip"
  rm -f build/SoundMaxxing.dSYM.zip
  ditto -c -k --keepParent --norsrc --noextattr --noqtn --noacl build/SoundMaxxing.dSYM build/SoundMaxxing.dSYM.zip
  echo "Built build/SoundMaxxing.dSYM.zip"
  # The build's IDs (one per kind of Mac), attached to the release: the crash report collector accepts
  # only reports from these builds (see collector/README.md).
  VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
  dwarfdump --uuid "$BIN" | awk -v v="$VERSION" '{gsub(/[()]/, "", $3); print v, $3, $2}' > build/build-ids.txt
  echo "Built build/build-ids.txt"
fi

if [[ "$MODE" == "install" ]]; then
  pkill -x SoundMaxxing 2>/dev/null || true
  for _ in {1..50}; do pgrep -x SoundMaxxing >/dev/null || break; sleep 0.1; done  # let it hand back the sound
  rm -rf "/Applications/SoundMaxxing.app"
  cp -R "$APP" /Applications/
  open "/Applications/SoundMaxxing.app"
  echo "Installed in /Applications and started. Look for the speaker icon in the menu bar."
fi

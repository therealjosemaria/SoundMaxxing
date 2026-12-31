#!/usr/bin/env bash
# Builds SoundMaxxing's lip-sync output (SoundMaxxing.driver) into ../build. The main build.sh runs this
# and puts the driver inside the app, which installs it when you turn on lip sync. Bump CFBundleVersion in
# Info.plist whenever the driver changes: install.sh offers the update by that number.
set -euo pipefail
cd "$(dirname "$0")"

OUT=../build/SoundMaxxing.driver
ARCHS=(${SOUNDMAXXING_ARCHS:-arm64 x86_64})
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" ../build/obj
cp Info.plist "$OUT/Contents/Info.plist"
for arch in "${ARCHS[@]}"; do
  clang -bundle -arch "$arch" -mmacosx-version-min=14.2 -O2 -Wall -Wextra -Werror \
    -framework CoreAudio -framework CoreFoundation \
    -o "../build/obj/SoundMaxxingDriver-$arch" SoundMaxxingDriver.c
done
lipo -create -output "$OUT/Contents/MacOS/SoundMaxxingDriver" "${ARCHS[@]/#/../build/obj/SoundMaxxingDriver-}"

# SOUNDMAXXING_SIGN=- signs it ad-hoc (the release does); otherwise an "Apple Development" identity if any.
IDENTITY=${SOUNDMAXXING_SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $2; exit}')}
codesign --force --timestamp=none --sign "${IDENTITY:--}" "$OUT"
echo "Built $OUT"

#!/bin/bash
# Builds the test harness from the app's own sources and runs every test against it:
#   proto.mjs   pairing and the connection protocol (codes, keys, replays, other sites, the local API)
#   timing.mjs  timing corrections, the shared delay, pausing and resuming, page states, mute, renaming
#   chrome.mjs  the real player page in headless Google Chrome: pairing, Forget, and what it says when paused
# Needs Xcode's command line tools (swiftc), Node.js 20 or later and, for chrome.mjs, Google Chrome (or set
# CHROME to another Chromium). The harness uses ports 8810 and 8811 and its own settings ("soundmaxxing-test");
# the installed app and its settings aren't touched. Everything it builds goes to tests/build.
set -uo pipefail
cd "$(dirname "$0")/.."
mkdir -p tests/build
sources=$(ls Sources/SoundMaxxing/*.swift | grep -v -e '/main.swift' -e '/AppUI.swift')
echo "Building the harness…"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos13.0" -o tests/build/soundmaxxing-test $sources tests/harness/main.swift || exit 1
cp Resources/player.html tests/build/
# Node 22 has WebSocket built in; Node 20 needs a flag for it.
flag=""
node -e 'if (typeof WebSocket === "undefined") process.exit(1)' 2>/dev/null || flag="--experimental-websocket"
failed=0
for test in proto timing chrome; do
  if [ "$test" = chrome ] && [ ! -x "${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}" ]; then
    echo "== chrome: skipped (no Google Chrome; set CHROME to a Chromium)"
    continue
  fi
  defaults delete soundmaxxing-test >/dev/null 2>&1
  echo "== $test"
  node $flag --no-warnings "tests/$test.mjs" | grep -v '^PASS' || true
  [ "${PIPESTATUS[0]}" -eq 0 ] || failed=1
done
defaults delete soundmaxxing-test >/dev/null 2>&1
pkill -f tests/build/soundmaxxing-test 2>/dev/null
[ $failed -eq 0 ] && echo "Every test passed." || echo "Some tests failed (FAIL lines above)."
exit $failed

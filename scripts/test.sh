#!/usr/bin/env bash
# Runs the Swift Testing suite. Works with full Xcode, or with Command Line Tools only (macOS 26+),
# where Swift Testing needs extra framework and macro-plugin paths.
# Extra arguments go to `swift test`, e.g. --sdk <path> --build-path .build-sdk26 to check another SDK.
set -euo pipefail
cd "$(dirname "$0")/.."

CLT="$(xcode-select -p)"
FRAMEWORKS="$CLT/Library/Developer/Frameworks"
LIBS="$CLT/Library/Developer/usr/lib"
# Newer CLT (Swift 6.4+) keep the Swift Testing macro plugin in a folder swift-build doesn't search.
TESTING_PLUGINS="$CLT/usr/lib/swift/host/plugins/testing"

args=()
[[ -d "$TESTING_PLUGINS" ]] && args+=(-Xswiftc -plugin-path -Xswiftc "$TESTING_PLUGINS")
if [[ -d "$FRAMEWORKS" ]]; then
  args+=(-Xswiftc -F -Xswiftc "$FRAMEWORKS" -Xlinker -F -Xlinker "$FRAMEWORKS" -Xlinker -rpath -Xlinker "$FRAMEWORKS")
fi
[[ -d "$LIBS" ]] && args+=(-Xlinker -rpath -Xlinker "$LIBS")

# ${args[@]+...}: bash 3.2 treats an empty array as unbound under `set -u`.
swift test ${args[@]+"${args[@]}"} "$@"

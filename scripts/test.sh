#!/usr/bin/env bash
# Runs the Swift Testing suite with Command Line Tools only (no Xcode).
set -euo pipefail
cd "$(dirname "$0")/.."

CLT="$(xcode-select -p)"
FRAMEWORKS="$CLT/Library/Developer/Frameworks"
LIBS="$CLT/Library/Developer/usr/lib"
# Newer CLT keep the Swift Testing macro plugin in its own folder that swift-build doesn't search.
TESTING_PLUGINS="$CLT/usr/lib/swift/host/plugins/testing"

swift test \
  -Xswiftc -plugin-path -Xswiftc "$TESTING_PLUGINS" \
  -Xswiftc -F -Xswiftc "$FRAMEWORKS" \
  -Xlinker -F -Xlinker "$FRAMEWORKS" \
  -Xlinker -rpath -Xlinker "$FRAMEWORKS" \
  -Xlinker -rpath -Xlinker "$LIBS" \
  "$@"

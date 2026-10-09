#!/usr/bin/env bash
# Builds build/DeletedAppCleaner.app. Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-debug}"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/DeletedAppCleaner.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/DeletedAppCleaner" "$APP/Contents/MacOS/DeletedAppCleaner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/cask-leftovers.json Resources/THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"

# Ad-hoc by default. A stable identity keeps the Full Disk Access grant across rebuilds.
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "Built $APP ($CONFIG)"

#!/usr/bin/env bash
# Builds build/DeletedAppCleaner.app. Usage: scripts/build-app.sh [debug|release]
# Optional env:
#   APP_VERSION        e.g. 0.2.0
#   BUILD_NUMBER       monotonically increasing integer for Sparkle
#   SPARKLE_PUBLIC_KEY EdDSA public key; turns on auto-updates in the bundle
#   SIGN_IDENTITY      code-signing certificate name (default: ad-hoc `-`)
#   UNIVERSAL          set to 1 on release builds to ship arm64 + x86_64 (default: 0)
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-debug}"
NAME="DeletedAppCleaner"
APP="build/$NAME.app"

BUILD_FLAGS=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=.")
if [[ "$CONFIG" == "release" && "${UNIVERSAL:-0}" == "1" ]]; then
  BUILD_FLAGS+=(--arch arm64 --arch x86_64)
fi

swift build -c "$CONFIG" --product "$NAME" "${BUILD_FLAGS[@]}"
BIN_DIR="$(swift build -c "$CONFIG" "${BUILD_FLAGS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
if [[ "$CONFIG" == "release" ]]; then
  strip -S "$APP/Contents/MacOS/$NAME"
fi

PLIST="$APP/Contents/Info.plist"
cp Resources/Info.plist "$PLIST"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp Resources/cask-leftovers.json Resources/THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"

if [[ -n "${APP_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$PLIST"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
fi
if [[ -n "${SPARKLE_PUBLIC_KEY:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :SUPublicEDKey" "$PLIST" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $SPARKLE_PUBLIC_KEY" "$PLIST"
fi

# Embed Sparkle.framework (the binary's rpath points at Contents/Frameworks).
SPARKLE_FRAMEWORK="$(find "$BIN_DIR" -maxdepth 2 -name Sparkle.framework -type d | head -1)"
if [[ -n "$SPARKLE_FRAMEWORK" ]]; then
  ditto "$SPARKLE_FRAMEWORK" "$APP/Contents/Frameworks/Sparkle.framework"
fi

# Ad-hoc by default. A stable identity keeps the Full Disk Access grant across rebuilds and updates.
IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --deep --sign - "$APP"
else
  SIGN=(codesign --force --options runtime --timestamp --sign "$IDENTITY")
  if [[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]]; then
    SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
    "${SIGN[@]}" "$SPARKLE/XPCServices/Installer.xpc"
    "${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
    "${SIGN[@]}" "$SPARKLE/Autoupdate"
    "${SIGN[@]}" "$SPARKLE/Updater.app"
    "${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
  fi
  "${SIGN[@]}" "$APP"
fi
echo "Built $APP ($CONFIG)"

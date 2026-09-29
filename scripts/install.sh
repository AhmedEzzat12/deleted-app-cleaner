#!/usr/bin/env bash
# Installs a release build to ~/Applications. Grant Full Disk Access to THIS copy: with ad-hoc signing every
# rebuild is a new identity to macOS privacy, so the grant only survives until the next install.
# Set SIGN_IDENTITY to a code-signing certificate to keep grants across reinstalls.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh release
osascript -e 'tell application id "com.ahmede.DeletedAppCleaner" to quit' >/dev/null 2>&1 || true
for _ in $(seq 1 50); do pgrep -f "DeletedAppCleaner.app/Contents/MacOS" >/dev/null || break; sleep 0.1; done

DEST="$HOME/Applications/DeletedAppCleaner.app"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R build/DeletedAppCleaner.app "$DEST"
echo "Installed $DEST"
open "$DEST"

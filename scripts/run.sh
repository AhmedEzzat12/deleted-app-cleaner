#!/usr/bin/env bash
# Builds the debug app, quits any running copy, and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build-app.sh debug
osascript -e 'tell application id "com.ahmede.DeletedAppCleaner" to quit' >/dev/null 2>&1 || true
# `quit` returns before the process exits; opening too early hands off to the dying instance.
for _ in $(seq 1 50); do pgrep -f "DeletedAppCleaner.app/Contents/MacOS" >/dev/null || break; sleep 0.1; done
open build/DeletedAppCleaner.app

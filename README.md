<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Deleted App Cleaner icon"></p>

# Deleted App Cleaner

A small native macOS app that finds files left behind by apps you already deleted, shows you exactly what they are,
and cleans them — to the Trash by default.

Dragging an app to the Trash removes only the `.app` bundle. Its caches, preferences, containers, launch agents,
privileged helpers and installer receipts stay behind. macOS keeps no record of deleted apps, so this app works
backwards: it builds the set of everything still installed, then reports Library items whose owner is not in it.

## How it decides

Every leftover gets a confidence level. Only **High** items are pre-checked.

| Level | Meaning |
|---|---|
| **High** | Launch job whose program no longer exists · installer receipt whose files are all gone · reverse-DNS ID (`com.foo.Bar`) with no installed app from that vendor |
| **Medium** | Same vendor still has apps installed · plain-name folder (`Spotify`) matching nothing installed · group container of an unknown team |
| **Low** | Anything name-based that was modified in the last 7 days (something may still use it) |

"Installed" is deliberately generous: app bundles (walked recursively for helpers and extensions), Spotlight,
running apps, loaded launchd jobs, code-signing team IDs, command-line tools and Homebrew packages. Apple
components, third-party SDK storage (Amplitude, Segment, Bugsnag…) and system folders are never shown.

Scanned locations: `~/Library` Application Support, Caches, Logs, Preferences (+ByHost), Containers, Group
Containers, Application Scripts, Saved Application State, HTTPStorages, WebKit, Cookies, LaunchAgents, crash
reports; `/Library` Application Support, Caches, Logs, Preferences, LaunchAgents, LaunchDaemons,
PrivilegedHelperTools; and installer receipts (`pkgutil`).

## Safety

- **Move to Trash** is the default; permanent delete is an explicit opt-in checkbox.
- Only visible, checked items are cleaned — filters and search never clean hidden items.
- Every path must be a direct child of a scanned location; anything else is refused.
- Results older than 15 minutes must be rescanned before cleaning; items that became symlinks or whose app is
  running at clean time are skipped.
- System-wide items are removed in one batch behind the standard macOS administrator prompt. Launch jobs are
  unloaded first. In Trash mode, installer receipts are moved to the Trash rather than forgotten.

## Build & run

Requires macOS 14+ and Swift 6 (Command Line Tools are enough — no Xcode).

```bash
scripts/test.sh              # unit tests (Swift Testing)
scripts/run.sh               # build a debug .app and launch it
scripts/install.sh           # release build → ~/Applications/DeletedAppCleaner.app
swift scripts/make-icon.swift  # regenerate Resources/AppIcon.icns
```

`DeletedAppCleaner --list` (the binary inside the app) prints a read-only scan without opening the UI.

### Full Disk Access

Containers and other protected data are only visible with Full Disk Access (System Settings → Privacy & Security
→ Full Disk Access). Grant it to the copy in `~/Applications`, then quit and reopen the app.

Builds are ad-hoc signed, so macOS treats every rebuild as a new app and drops the grant. Export `SIGN_IDENTITY`
with the name of a code-signing certificate to keep it across rebuilds.

## Layout

```
Sources/CleanerCore/        pure logic: owner parsing, installed index, confidence rules, grouping, safety
Sources/DeletedAppCleaner/  SwiftUI app: disk scanning, receipts, deletion, UI
Tests/CleanerCoreTests/     unit + real-world regression tests
docs/superpowers/specs/     design spec
```

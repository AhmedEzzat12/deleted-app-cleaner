<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Deleted App Cleaner icon"></p>

# Deleted App Cleaner

A small native macOS app that finds files left behind by apps you already deleted, shows you exactly what they are,
and cleans them — to the Trash by default.

Dragging an app to the Trash removes only the `.app` bundle. Its caches, preferences, containers, launch agents,
privileged helpers and installer receipts stay behind. macOS keeps no record of deleted apps, so this app works
backwards: it builds the set of everything still installed, then reports Library items whose owner is not in it.

## How it decides

Every candidate is scored from independent evidence ([design](docs/superpowers/specs/2026-10-09-evidence-scoring-design.md)).
Proof that something installed owns it hides it outright: a macOS component (names harvested from the system
volume), the same code-signing team as an installed app, a container an installed app declares in its
entitlements, or a Homebrew cask whose app is installed.

Otherwise points add up — e.g. **+4** the app was seen installed on an earlier scan and is now gone, **+3** a launch
job's program is missing, **+3** Homebrew lists the path as that app's leftover, **+2** InstallHistory shows it was
installed, **+2** no installed app has its bundle ID, **+1** a folder name matches nothing; **−2** another app from the
vendor is installed, **−3** it was modified in the last 30 days.

| Score | Level | |
|---|---|---|
| 4+ | **High** | pre-checked |
| 2–3 | **Medium** | shown, unchecked |
| 1 | **Review** | hidden unless "Include Review" is selected |

Hover a leftover's reason to see each signal and the total score.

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

Runs on macOS 14 and later, including macOS 26 (Tahoe) and 27. Builds with Swift 6 and Command Line Tools alone —
no Xcode; the build and tests are checked against both the macOS 26 and 27 SDKs:

```bash
scripts/test.sh --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk --build-path .build-sdk26
```

SwiftUI's `@State` is avoided on purpose: from the macOS 27 SDK it is a macro whose plugin ships only with Xcode.

```bash
scripts/test.sh              # unit tests (Swift Testing)
scripts/run.sh               # build a debug .app and launch it
scripts/install.sh           # release build → ~/Applications/DeletedAppCleaner.app
swift scripts/make-icon.swift  # regenerate Resources/AppIcon.icns
swift scripts/update-cask-index.swift  # refresh Resources/cask-leftovers.json from Homebrew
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

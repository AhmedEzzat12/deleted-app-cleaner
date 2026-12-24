<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Deleted App Cleaner icon"></p>

# Deleted App Cleaner

A small native macOS app that finds files left behind by apps you already deleted, cleans locally built debug/dev
app copies, uninstalls installed apps together with their data, and lets you undo cleans from History — moving
everything to the Trash by default.

Dragging an app to the Trash removes only the `.app` bundle. Its caches, preferences, containers, launch agents,
privileged helpers, plug-ins, temporary files and installer receipts stay behind. macOS keeps no record of deleted
apps, so this app works backwards: it builds the set of everything still installed, then reports Library items
whose owner is not in it.

## Modes

- **Leftovers:** Finds and groups files left behind by deleted apps, scored by independent evidence.
- **Builds:** Finds locally built `.app` copies in Xcode `DerivedData`, `Archives`, and project `build`/`.build`
  folders. Removes `.app` copies by default, with an opt-in checkbox to remove the enclosing derived-data/build
  folder too. `.xcarchive` bundles are kept separate and never pre-selected (rebuilding can't recreate shipped
  binaries or dSYMs). Data left behind by test builds is listed (unchecked) only when no real copy of the app is
  installed. Local builds never count as installed apps, so stale builds can't hide real leftovers.
- **Installed:** Plans and performs a full app uninstall (the `.app` bundle plus everything it owns), skipping
  anything shared with another installed app and asking the app to quit cleanly first.
- **Clean History & Undo (`⌘Y`):** Tracks every clean and lets you restore trashed items back to their original
  locations until you empty the Trash.

## How leftover detection decides

Every candidate is scored from independent evidence ([design](docs/superpowers/specs/2026-10-09-evidence-scoring-design.md)).
Proof that something installed owns it hides it outright: a macOS component (names harvested from the system
volume), the same code-signing team as an installed app, a container an installed app declares in its
entitlements, a Homebrew cask whose app is installed, or a LaunchServices check.

Otherwise points add up — e.g. **+4** the app was seen installed on an earlier scan and is now gone, **+3** a launch
job's program is missing, **+3** Homebrew lists the path as that app's leftover, **+2** InstallHistory shows it was
installed, **+2** no installed app has its bundle ID, **+1** a folder name matches nothing; **−2** another app from the
vendor is installed, **−3** it was modified in the last 30 days.

| Score | Level | |
|---|---|---|
| 4+ | **High** | pre-checked (unless capped by a doubt signal) |
| 2–3 | **Medium** | shown, unchecked |
| 1 | **Review** | hidden unless "Include Review" is selected |

Hover a leftover's reason to see each signal and the total score.

Scanned locations: `~/Library` Application Support, Caches, Logs, Preferences (+ByHost), Containers, Group
Containers, Application Scripts, Saved Application State, HTTPStorages, WebKit, Cookies, LaunchAgents, crash
reports, plug-ins (QuickLook, Spotlight, PreferencePanes, Services, Input Methods, Internet Plug-Ins, Screen Savers,
Audio Plug-Ins), per-user temporary/cache folders under `/private/var/folders`; `/Library` Application Support,
Caches, Logs, Preferences, LaunchAgents, LaunchDaemons, PrivilegedHelperTools, system plug-ins; and installer
receipts (`pkgutil`).

## Safety

- **Keep on doubt:** items that couldn't be read completely, password managers / authenticators / wallets, and
  results from an incomplete Spotlight scan are never pre-selected. Security/MDM/VPN background services and
  self-built privileged helpers are left alone. Apps on unplugged external volumes stay counted as installed.
- **Move to Trash** is the default; permanent delete is an explicit opt-in checkbox.
- **Undo & History:** trashed items (including system items, receipts, uninstalled apps, and local builds) can be
  restored while still in the Trash.
- Only visible, checked items are cleaned — filters and search never clean hidden items.
- Every path is re-validated right before deletion: must be a direct child of a scanned location (or a validated
  uninstallable app / local build), not a symlink, unchanged since the scan, and its owner must not be running or
  reinstalled.
- Results older than 15 minutes must be rescanned before cleaning.
- System-wide items are removed in one batch behind the standard macOS administrator prompt. Launch jobs are
  unloaded first. In Trash mode, installer receipts are moved to the Trash rather than forgotten.

## Build, run & release

Runs on macOS 14 and later, including macOS 26 (Tahoe) and 27. Builds with Swift 6 and Command Line Tools alone —
no Xcode; the build and tests are checked against both the macOS 26 and 27 SDKs:

```bash
scripts/test.sh --sdk /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk --build-path .build-sdk26
```

SwiftUI's `@State` is avoided on purpose: from the macOS 27 SDK it is a macro whose plugin ships only with Xcode.

```bash
scripts/test.sh                                  # unit tests (Swift Testing)
scripts/run.sh                                   # build a debug .app and launch it
scripts/install.sh                               # release build → ~/Applications/DeletedAppCleaner.app
scripts/release.sh <version>                     # build, sign with Sparkle, publish GitHub release + appcast
scripts/release-screenshots.sh <v> img "cap" ... # attach UI screenshots to a release
swift scripts/make-icon.swift                    # regenerate Resources/AppIcon.icns
swift scripts/update-cask-index.swift            # refresh Resources/cask-leftovers.json from Homebrew
```

Read-only CLI inspection (using the binary inside the app or `.build`):
- `DeletedAppCleaner --list` — prints deleted-app leftovers without opening the UI.
- `DeletedAppCleaner --plan [name]` — prints the uninstall plan for matching installed app(s).
- `DeletedAppCleaner --builds [--folders]` — prints discovered local build copies (or enclosing build folders).

### Auto-updates (Sparkle)

Release builds published with `scripts/release.sh` embed [Sparkle](https://sparkle-project.github.io/) and check
`appcast.xml` from GitHub Releases (`Deleted App Cleaner → Check for Updates…`). Local debug builds omit
`SUPublicEDKey` so they never attempt update checks.

### Full Disk Access

Containers and other protected data are only visible with Full Disk Access (System Settings → Privacy & Security
→ Full Disk Access). Grant it to the copy in `~/Applications`, then quit and reopen the app.

Builds are ad-hoc signed by default, so macOS treats every rebuild or ad-hoc auto-update as a new app and drops the
grant. Export `SIGN_IDENTITY` with a Developer ID certificate name to keep grants across updates.

## Layout

```
Sources/CleanerCore/        pure logic: owner parsing, installed index, confidence rules, grouping,
                            uninstall planning, local build classification, history & safety
Sources/DeletedAppCleaner/  SwiftUI app: disk scanning, receipts, deletion, restore, Sparkle updater, UI
Tests/CleanerCoreTests/     unit + real-world regression tests
docs/superpowers/specs/     design specs
```

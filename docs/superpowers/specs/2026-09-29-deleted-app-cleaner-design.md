# Deleted App Cleaner — v1 Design

Date: 2026-09-29
Status: Approved direction (user: "just go ahead and build")

## 1. Goal

A small native macOS window app that (1) identifies apps that were deleted but left files behind,
(2) shows each deleted app's leftovers with size, location and a confidence level, and (3) cleans the selected
leftovers — to the Trash by default, permanently on request, including system-wide items via the standard
admin password prompt.

### Non-goals (v1)
Uninstalling apps that are still installed, scheduled/background scans, menu bar UI, App Store/sandbox distribution,
a privileged helper tool, localization.

## 2. Platform & Tooling
- macOS 14+, SwiftPM + Command Line Tools only (no Xcode). Swift 6 language mode.
- `scripts/test.sh` runs `swift test` with the CLT `Testing.framework` search paths.
- `scripts/build-app.sh` assembles and ad-hoc signs `build/DeletedAppCleaner.app` (`SIGN_IDENTITY` overrides).
- Not sandboxed (it must read and delete other apps' data). Full Disk Access recommended; the app detects its absence
  (TCC.db readability) and links to System Settings.

## 3. Architecture

```
Sources/CleanerCore/        pure Foundation: every decision (matching, confidence, grouping, safety)
Sources/DeletedAppCleaner/  SwiftUI + AppKit: disk scanning, deletion, UI
Tests/CleanerCoreTests/     Swift Testing
```

| Core unit | Responsibility |
|---|---|
| `Models` | `ScannedItem` (raw disk evidence), `Leftover`, `DeletedApp`, `Confidence`, `LeftoverKind`, `Scope` |
| `LeftoverLocations` | Catalog of scanned folders: kind, scope, path, entry filter |
| `CandidateExtractor` | File/folder name → `OwnerKey` (`.bundleID`, `.teamGroup`, `.name`) |
| `InstalledAppIndex` | Everything considered "installed": bundle IDs (+ all prefixes), vendors, team IDs, name keys |
| `SafetyRules` | Hard exclusions (Apple, system denylist, dev-tool caches, symlinks, hidden, user allowlist) |
| `OrphanMatcher` | ScannedItem + index → `Leftover?` with confidence and human-readable reason |
| `LeftoverGrouper` | Leftovers → `[DeletedApp]` grouped by owner, display name chosen |

App target: `InstalledAppCollector`, `FileSystemScanner`, `ReceiptInspector`, `DeletionService`,
`PermissionChecker`, `AppModel` (`@Observable @MainActor`), SwiftUI views.

## 4. "Installed" signals (union — bigger is safer)
1. App bundles under `/Applications`, `~/Applications`, `/System/Applications`, `/System/Library/CoreServices`,
   `/Library/Application Support` (depth-limited), each opened recursively for nested helpers
   (`Contents/Library/*`, `Helpers`, `XPCServices`, `PlugIns`, `Frameworks/*`), including helper tool file names in
   `Contents/Library/LaunchServices`.
2. Spotlight: `mdfind kMDItemContentType == 'com.apple.application-bundle'`.
3. Running applications' bundle IDs; labels from `launchctl list`.
4. Team IDs from the code signature of each top-level app.
5. Command names on `PATH`/Homebrew bins, Homebrew Cellar and Caskroom entries → name keys.

## 5. Locations
User `~/Library/`: Application Support, Caches, Logs, Preferences, Preferences/ByHost, Containers, Group Containers,
Application Scripts, Saved Application State, HTTPStorages, WebKit, Cookies, LaunchAgents, Logs/DiagnosticReports.
System: `/Library/` Application Support, Caches, Logs, Preferences, LaunchAgents, LaunchDaemons,
PrivilegedHelperTools; package receipts (`pkgutil`).

## 6. Confidence rules (first match wins)
| Level | Rule | Pre-selected |
|---|---|---|
| High | Launch agent/daemon whose program is missing from disk | yes |
| High | Package receipt: none of its sampled installed files exist | yes |
| High | Reverse-DNS key not installed (no equality, ancestor or descendant) and no installed app from same vendor | yes |
| Medium | Reverse-DNS key not installed, but same vendor has installed apps | no |
| Medium | Group container whose team ID matches no installed app | no |
| Medium | Plain-name folder matching no installed name key | no |
| Low | Any name-based rule above, but content modified within the last 7 days | no |

Launch jobs whose program exists outside `/Library/PrivilegedHelperTools` are treated as installed (e.g. Homebrew
services). Receipts with unknown file state are never reported.

Hard exclusions: `com.apple.*`, `group.com.apple.*`, system folder denylist, developer-tool caches denylist,
hidden entries, symlinks, user-ignored keys.

## 7. Grouping
Reverse-DNS keys merge when one is a dotted prefix of another. Name keys join a group whose key has a matching
component (≥ 4 chars). Team groups join the single group of the same vendor, else stand alone. Display name:
metadata hint (`CFBundleName` found in leftovers) → original name-folder → capitalized, non-generic key component.

## 8. Cleaning
- Default: move to Trash (user items via `FileManager.trashItem`; system items `mv` into `~/.Trash` as root).
- Optional: permanent (`removeItem` / `rm -rf`).
- System items are batched into one `osascript … with administrator privileges` call (one password prompt).
- Launch jobs are `launchctl bootout` before removal; receipts are removed with `pkgutil --forget`.
- Every path is re-validated to lie inside a catalog location before deletion; per-item results reported.
- Confirmation sheet before any clean shows count, size, mode and whether admin rights are required.

## 9. UI
`NavigationSplitView`: sidebar of deleted apps (name, confidence, size, item count, filter by minimum confidence,
search); detail lists leftovers grouped by kind with checkbox, path, size, confidence, reason, modified date and
context menu (Reveal in Finder, Copy Path, Always Ignore). Bottom bar: selection summary, Trash/permanent toggle,
Clean. Banner when Full Disk Access is missing.

## 10. Testing
Swift Testing over CleanerCore with fixed `now`: extractor parsing (plist, ByHost UUID, savedState, group containers,
crash reports), index prefix logic, every confidence rule, recency downgrade, safety exclusions, grouping and naming.
Scanner/deletion verified manually.

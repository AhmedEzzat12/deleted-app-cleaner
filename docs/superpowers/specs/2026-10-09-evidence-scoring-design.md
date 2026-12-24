# Evidence Scoring — v2 Detection Design

Date: 2026-10-09
Status: Implemented. Replaces the "first rule wins" confidence table (§6) of the v1 spec.

## Why

On a real Mac, 59% of v1 findings came from one rule: "a folder name matches nothing installed". Absence is weak
evidence: macOS internals (`WindowServer`), developer-tool caches and helpers of installed apps all look like that.
Measured false positives also included installer receipts of self-updating apps (Microsoft Word: AutoUpdate replaces
the files a receipt lists) and an installed app's privileged helper.

## Model

`OrphanMatcher` first looks for **proof of ownership**; any proof hides the item:

- Apple / SDK / system-folder exclusions (`SafetyRules`), plus a **system vocabulary**: every framework, daemon, tool,
  launchd label and Mach service name on the sealed system volume, harvested per macOS build and cached
  (`SystemVocabulary`). Measured: 11/22 macOS-internal names caught, 0/23 third-party names matched.
- The item (helper tool) or its launch job's program is **signed by the team of an installed app**.
- An installed app's **entitlements** (`application-groups`, iCloud containers) name the container — including
  system apps (Shortcuts owns `group.is.workflow.my.app`).
- A **Homebrew cask** whose app is installed lists the path. Casks with no identifiable app give no evidence.
- The owner bundle ID, a launch job's associated bundle IDs, or a receipt's package ID is installed.

Otherwise signals add up (`Evidence.Kind.points`):

| Signal | Points |
|---|---|
| Watched the app disappear between scans (deletion log) | +4 |
| Launch job program missing (not on an external volume / protected folder) | +3 |
| Receipt: every `.app` it installed is gone (and no same-named app is installed) | +3 |
| Homebrew lists the path as a leftover of an app that is not installed | +3 |
| Receipt without app bundle: sampled files gone | +2 (+1 for ≤ 2 files) |
| InstallHistory.plist shows the app was installed | +2 |
| Reverse-DNS owner not installed | +2 |
| Group container of an unknown team · plain name matches nothing | +1 |
| Same vendor has installed apps | −2 |
| Name starts with an installed app's name (≥ 5 chars) | −2 |
| Modified within 30 days (ignored when the deletion was observed) | −3 |

Score ≥ 4 → High (pre-checked) · 2–3 → Medium · 1 → Review (hidden by default) · ≤ 0 → not shown.

Receipts installed into a staging folder (`*.noindex`, Caches, temp) and receipts whose bundle-ID-named components
now live in a helper/launchd folder give no evidence.

## Evidence sources

| Source | Code | Notes |
|---|---|---|
| Deletion log | `DeletionLog`, `DeletionLogStore` | Snapshot of `/Applications` + `~/Applications` apps saved each scan; apps on `/Volumes` never logged; reinstalling clears the record. Not written by `--list`. |
| Install history | `InstallHistory`, `InstallHistoryReader` | App Store installs carry bundle IDs; pkg installs carry package IDs. Misses drag-installed apps. |
| Homebrew casks | `CaskIndex`, `scripts/update-cask-index.swift` | ~1.8 MB bundled index (BSD-2 data). Item-level patterns only; patterns with < 4 literal characters ignored. Cask identity recovered from `quit`, `app`, deleted `.app` paths and reverse-DNS leftover names. |
| System vocabulary | `SystemVocabulary` | Cached in `~/Library/Caches/com.ahmede.DeletedAppCleaner/`. |
| Signatures & entitlements | `InstalledAppCollector.signingInfo` | Team ID + container entitlements of every top-level app. |

## Rejected

- **Apple Foundation Models** for classification: 7/18 correct on known names (1/8 macOS names recognized), needs
  Apple Intelligence, and `@Generable` needs an Xcode-only macro plugin. Not a safe deletion signal.
- **String search inside system binaries**: finds macOS names but also Telegram, Spotify, Slack, Postman.
- **LaunchServices records of deleted apps**: inconsistent (Slack and Arc already purged).

## Measured effect (same Mac, read-only `--list`, no Full Disk Access)

| | v1 | v2 |
|---|---|---|
| Items flagged | 217 | 56 |
| Shown by default (Medium + High) | ~189 | 14 |
| Pre-checked (High) | — | 4 |

Every item shown by default belongs to an app verified absent from disk.

## Later additions (v2.1+)

- **Keep on doubt:** unreadable/timed-out measurements (`activityUnknown`) and sensitive data (password managers,
  authenticators, wallets) cap confidence at Medium so they are never pre-checked. Security/MDM/VPN background
  services and non-Developer-ID helpers are excluded outright. Unmounted external volumes stay counted as installed;
  mid-update apps whose bundle path still exists are not logged as deleted; every item's `FileIdentity` (device,
  inode, mtime) and LaunchServices state are re-checked right before deletion.
- **Additional locations:** user/system plug-in directories (requiring positive evidence beyond mere absence) and
  per-user temp/cache folders under `/private/var/folders` (reverse-DNS names only).
- **Undo & Clean History:** `CleanHistory` + `RestoreService` record Trash destinations and restore trashed items
  (user items, admin items, receipts, uninstalled apps, and local builds) after validating paths stay inside
  `~/.Trash` and recognized targets.
- **Installed Apps uninstaller:** `UninstallPlanner` reuses `OrphanMatcher` by projecting the selected app out of
  `ScanInventory` and synthesizing a `DeletedAppRecord`, preserving anything shared with another installed app.
  `CaskIndex` splits literal paths into an O(1) map and `CandidateExtractor` uses UTF-8 byte checks, cutting full
  scans from ~14s to ~7.5s and planning all installed apps in ~12s with zero cross-app overlaps.
- **Local Builds:** `LocalBuild` classifies `.app` bundles under `build`, `.build`, and `DerivedData` as `.product`
  and `.xcarchive` bundles as `.archive` (ignoring installed apps, nested bundles, and dependency folders). Local
  builds are excluded from `InstalledAppIndex` and `LiveApps`, grouped by app (merging copies sharing a build
  folder), and cleaned either as `.app` copies (default) or enclosing derived-data/xcodebuild folders (never
  touching sibling `.xcarchive` bundles). Test-build Library data is attached (capped at Medium) only when no real
  copy of the app is installed.

# Deleted App Cleaner — Project Rules

## Build & SDK Constraints
- Builds with Swift 6 and Command Line Tools alone (no Xcode). Avoid `@State` so both the macOS 26 and macOS 27 CLT SDKs compile without Xcode's macro plugins.
- Run `scripts/test.sh` after core changes, and verify `scripts/build-app.sh debug` (and macOS 26 SDK build when modifying SwiftUI/AppKit code).

## Releases & UI Screenshots Rule
- After every release that introduces or changes UI features, attach updated screenshots to the GitHub release using:
  ```bash
  scripts/release-screenshots.sh <version> <image.png> "<caption>" [...]
  ```
  or update the demo video to showcase the new UI.
- Never publish screenshots containing sensitive personal paths or private app data.
- Releases are built and published with `scripts/release.sh <version>`, which embeds Sparkle (`SUPublicEDKey`), generates `build/appcast.xml`, and uploads `DeletedAppCleaner.zip` + `appcast.xml` to GitHub Releases.

#!/usr/bin/env bash
# Publishes a GitHub release with Sparkle auto-update metadata:
#   1. runs the tests and builds the release .app with version <version>
#   2. signs the zip with your Sparkle EdDSA key (stored in login keychain; created on first run)
#   3. writes build/appcast.xml and creates GitHub release v<version> with DeletedAppCleaner.zip and appcast.xml
#
# Usage: scripts/release.sh <version, e.g. 0.2.0>
# Optional env:
#   RELEASE_NOTES  path to custom release notes file (otherwise generated from feat:/fix: commits)
#   SIGN_IDENTITY  code-signing certificate name (auto-detects Developer ID if present; falls back to ad-hoc)
#   NOTARY_PROFILE notarytool keychain profile (optional; used only with Developer ID signing)
#   UNIVERSAL      1 for universal arm64+x86_64 release builds (default: 1)
#
# Back up the Sparkle EdDSA key once (losing it means installed copies can't verify future updates):
#   .build/sparkle-tools/*/bin/generate_keys -x ~/sparkle-private-key.txt
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?Usage: scripts/release.sh <version, e.g. 0.2.0>}"
TAG="v$VERSION"

if ! command -v gh >/dev/null || ! gh auth status >/dev/null 2>&1; then
  echo "Install and sign in to the GitHub CLI first: brew install gh && gh auth login" >&2; exit 1
fi
if ! git rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1; then
  echo "This branch has no upstream on GitHub yet; publish the branch first." >&2; exit 1
fi
if [[ -n "$(git status --porcelain)" ]]; then
  echo "Commit or stash your changes first." >&2; exit 1
fi
git fetch --quiet --tags origin
if [[ "$(git rev-parse HEAD)" != "$(git rev-parse '@{u}')" ]]; then
  echo "Push your commits first — the release tag points at what's on GitHub." >&2; exit 1
fi
if gh release view "$TAG" >/dev/null 2>&1; then
  echo "Release $TAG already exists." >&2; exit 1
fi

source scripts/sparkle-tools.sh
"$SPARKLE_BIN/generate_keys" >/dev/null
export SPARKLE_PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" -p)"
export APP_VERSION="$VERSION"
export BUILD_NUMBER="$(git rev-list --count HEAD)"
export UNIVERSAL="${UNIVERSAL:-1}"

scripts/test.sh
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
fi
export SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "Signing ad-hoc (note: macOS drops Full Disk Access after each ad-hoc auto-update)."
else
  echo "Signing with: $SIGN_IDENTITY"
fi
scripts/build-app.sh release

NOTARY_PROFILE="${NOTARY_PROFILE:-dac-notary}"
if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
  if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    rm -f build/notarize.zip
    ditto -c -k --keepParent build/DeletedAppCleaner.app build/notarize.zip
    RESULT="$(xcrun notarytool submit build/notarize.zip --keychain-profile "$NOTARY_PROFILE" --wait --output-format json)"
    rm -f build/notarize.zip
    if [[ "$(printf '%s' "$RESULT" | plutil -extract status raw -o - - 2>/dev/null)" != "Accepted" ]]; then
      echo "Notarization failed: $RESULT" >&2
      exit 1
    fi
    xcrun stapler staple build/DeletedAppCleaner.app
  else
    echo "Not notarizing: no notary profile \"$NOTARY_PROFILE\". Updates still work." >&2
  fi
fi

ZIP="build/DeletedAppCleaner.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/DeletedAppCleaner.app "$ZIP"

NOTES="build/release-notes.txt"
if [[ -n "${RELEASE_NOTES:-}" ]]; then
  cp "$RELEASE_NOTES" "$NOTES"
else
  PREVIOUS_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  git log ${PREVIOUS_TAG:+"$PREVIOUS_TAG..HEAD"} --format=%s \
    | { grep -E '^(feat|fix)(\(app\))?: ' || true; } \
    | sed -E 's/^(feat|fix)(\([^)]*\))?: //' \
    | awk '{ print "• " toupper(substr($0, 1, 1)) substr($0, 2) }' > "$NOTES"
  [[ -s "$NOTES" ]] || echo "• Improvements and fixes." > "$NOTES"
fi
echo "Release notes:"; cat "$NOTES"
scripts/make-appcast.sh "$VERSION" "$BUILD_NUMBER" "$ZIP" "$NOTES"

gh release create "$TAG" "$ZIP" build/appcast.xml \
  --target "$(git rev-parse HEAD)" --title "Deleted App Cleaner $VERSION" --notes-file "$NOTES"
echo "Published $TAG"
echo "Release media rule — if this release has new or changed UI, attach screenshots or update the demo video:"
echo "  scripts/release-screenshots.sh $VERSION <image.png> \"<caption>\" ..."

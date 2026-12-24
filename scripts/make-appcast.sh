#!/usr/bin/env bash
# Writes build/appcast.xml — the feed Sparkle checks — for one release, with the zip's EdDSA signature.
# Usage: scripts/make-appcast.sh <version> <build-number> <zip> [release-notes.txt]
# Signs with the Sparkle key in your login keychain, or with $SPARKLE_PRIVATE_KEY when set.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="$1"
BUILD="$2"
ZIP="$3"
NOTES_FILE="${4:-}"
REPO="${GITHUB_REPOSITORY:-AhmedEzzat12/deleted-app-cleaner}"
source scripts/sparkle-tools.sh

if [[ -n "${SPARKLE_PRIVATE_KEY:-}" ]]; then
  ENCLOSURE_ATTRS="$(printf '%s' "$SPARKLE_PRIVATE_KEY" | "$SPARKLE_BIN/sign_update" --ed-key-file - "$ZIP")"
else
  ENCLOSURE_ATTRS="$("$SPARKLE_BIN/sign_update" "$ZIP")"
fi
URL="https://github.com/$REPO/releases/download/v$VERSION/$(basename "$ZIP")"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Resources/Info.plist)"
DESCRIPTION=""
if [[ -n "$NOTES_FILE" ]]; then
  DESCRIPTION="<description sparkle:format=\"plain-text\"><![CDATA[$(cat "$NOTES_FILE")]]></description>"
fi

mkdir -p build
cat > build/appcast.xml <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Deleted App Cleaner</title>
    <item>
      <title>Version $VERSION</title>
      <pubDate>$PUB_DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      $DESCRIPTION
      <enclosure url="$URL" type="application/octet-stream" $ENCLOSURE_ATTRS/>
    </item>
  </channel>
</rss>
EOF
echo "Wrote build/appcast.xml for $VERSION ($BUILD)"

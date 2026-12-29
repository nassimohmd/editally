#!/bin/bash
# Makes a release your friends' copies of Trimtime will offer to install.
#   scripts/release.sh 0.2.0            (optionally: scripts/release.sh 0.2.0 notes.md)
# Bumps the version, builds and signs the app, zips it, signs the zip with your update key and
# writes appcast.xml. Then upload both files to a GitHub release (it prints how).
set -e
cd "$(dirname "$0")/.."
source scripts/config.sh
VERSION="$1"; NOTES="$2"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "Usage: scripts/release.sh <version, e.g. 0.2.0> [notes.md]"; exit 1; }
scripts/fetch-sparkle.sh

# The update-signing key lives in your login Keychain. Back it up: lose it and existing copies
# can't take updates any more.
if ! Vendor/sparkle-bin/generate_keys -p >/dev/null 2>&1; then
  echo "No update-signing key in your Keychain. Creating one (one time)..."
  Vendor/sparkle-bin/generate_keys
fi

PLIST=Resources/Info.plist
BUILD=$(( $(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST") + 1 ))
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"
echo "Version $VERSION (build $BUILD)"

scripts/build.sh

OUT="releases/$VERSION"
rm -rf "$OUT" && mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent build/Trimtime.app "$OUT/Trimtime-$VERSION.zip"
[ -n "$NOTES" ] && cp "$NOTES" "$OUT/Trimtime-$VERSION.md"
TAG="v$VERSION"
Vendor/sparkle-bin/generate_appcast --download-url-prefix "https://github.com/$GITHUB_REPO/releases/download/$TAG/" \
  --embed-release-notes "$OUT"
rm -f "$OUT/Trimtime-$VERSION.md"

cat <<MSG

Release ready in $OUT:
  Trimtime-$VERSION.zip   the app (also what you send a friend for a first install)
  appcast.xml            the update feed

Next: on https://github.com/$GITHUB_REPO/releases/new create the tag $TAG, attach both files,
and publish it. Copies of Trimtime pick it up at their next check (about once a day), or
straight away from Settings → Check for Updates….
MSG

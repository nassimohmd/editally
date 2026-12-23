#!/bin/bash
# Downloads the Sparkle update framework and its tools into Vendor/ (once).
set -e
cd "$(dirname "$0")/.."
source scripts/config.sh
[ -d Vendor/Sparkle.framework ] && [ -x Vendor/sparkle-bin/sign_update ] && exit 0
echo "Downloading Sparkle $SPARKLE_VERSION..."
TMP=$(mktemp -d)
curl -fsSL -o "$TMP/sparkle.tar.xz" \
  "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz"
mkdir "$TMP/x" && tar -xf "$TMP/sparkle.tar.xz" -C "$TMP/x"
mkdir -p Vendor && rm -rf Vendor/Sparkle.framework Vendor/sparkle-bin
mv "$TMP/x/Sparkle.framework" Vendor/ && mv "$TMP/x/bin" Vendor/sparkle-bin && cp "$TMP/x/LICENSE" Vendor/Sparkle-LICENSE
rm -rf "$TMP"

#!/bin/bash
# Builds and signs build/Trimtime.app. Used by build-app.command and scripts/release.sh.
cd "$(dirname "$0")/.."
source scripts/config.sh
APP=build/Trimtime.app
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

scripts/fetch-sparkle.sh || { echo "Could not download Sparkle"; exit 1; }
mkdir -p build
# Compile directly with swiftc (no Xcode needed; avoids the SwiftPM build-system issue on Swift 6.4).
if ! swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 \
    -F Vendor -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/Trimtime/*.swift -lsqlite3 -o build/Trimtime-bin 2>&1; then
  echo "BUILD FAILED"; exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp build/Trimtime-bin "$APP/Contents/MacOS/Trimtime"
cp Resources/Info.plist "$APP/Contents/Info.plist"
ditto Vendor/Sparkle.framework "$APP/Contents/Frameworks/Sparkle.framework"

# Update feed and the public half of the update-signing key (the private half stays in your
# login Keychain, created by Vendor/sparkle-bin/generate_keys).
PLIST="$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED_URL" "$PLIST"
/usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool true" "$PLIST"
if PUBKEY=$(Vendor/sparkle-bin/generate_keys -p 2>/dev/null) && [ -n "$PUBKEY" ]; then
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $PUBKEY" "$PLIST"
else
  echo "No update-signing key yet: this build can't install updates (run scripts/release.sh to set one up)"
fi

# App icon from Trimtime.icon (Icon Composer), compiled to Assets.car + Trimtime.icns.
if [ -d Trimtime.icon ]; then
  xcrun actool Trimtime.icon --compile "$APP/Contents/Resources" --app-icon Trimtime \
    --platform macosx --target-device mac --minimum-deployment-target 13.0 \
    --output-partial-info-plist build/icon-partial.plist >/dev/null 2>&1 \
    || echo "Icon compile failed (needs Xcode, not just the Command Line Tools); building without an icon"
fi
# Monochrome menu-bar icon (see Resources/MenuBarIcons/README.md).
if ls Resources/MenuBarIcons/*.png Resources/MenuBarIcons/*.pdf >/dev/null 2>&1; then
  mkdir -p "$APP/Contents/Resources/MenuBarIcons"
  cp Resources/MenuBarIcons/*.png Resources/MenuBarIcons/*.pdf "$APP/Contents/Resources/MenuBarIcons/" 2>/dev/null
fi

# A stable local signing identity keeps macOS's Accessibility permission across rebuilds.
# Created once; macOS asks for your login password to trust it for code signing.
if [ -z "$TRIMTIME_ADHOC" ] && ! security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "Creating local code-signing certificate \"$IDENTITY\" (one time)..."
  TMP=$(mktemp -d)
  cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
  # The system OpenSSL writes a key file macOS can import (Homebrew's OpenSSL 3+ needs extra flags).
  OPENSSL=/usr/bin/openssl
  $OPENSSL req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>&1
  $OPENSSL pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$IDENTITY" \
    -out "$TMP/id.p12" -passout pass:trimtime 2>&1
  if ! security import "$TMP/id.p12" -k "$KEYCHAIN" -P trimtime -T /usr/bin/codesign 2>&1; then
    echo "Could not import the signing key; leaving the certificate out"; rm -rf "$TMP"; TRIMTIME_ADHOC=1
  fi
  [ -z "$TRIMTIME_ADHOC" ] && security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" 2>&1
  rm -rf "$TMP"
fi

# Sign inside-out: Sparkle's helpers, then the framework, then the app.
sign_all() {
  local id="$1" fw="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  codesign -f -s "$id" -o runtime "$fw/XPCServices/Installer.xpc" &&
  codesign -f -s "$id" -o runtime --preserve-metadata=entitlements "$fw/XPCServices/Downloader.xpc" &&
  codesign -f -s "$id" -o runtime "$fw/Autoupdate" &&
  codesign -f -s "$id" -o runtime "$fw/Updater.app" &&
  codesign -f -s "$id" -o runtime "$APP/Contents/Frameworks/Sparkle.framework" &&
  codesign -f -s "$id" "$APP"
}
if [ -z "$TRIMTIME_ADHOC" ] && sign_all "$IDENTITY" 2>&1; then
  echo "Signed with \"$IDENTITY\""
else
  echo "Local signing unavailable; using ad-hoc signing (Accessibility may need re-granting after each update)"
  sign_all - 2>&1 || { echo "SIGNING FAILED"; exit 1; }
fi
codesign --verify --deep --strict "$APP" 2>&1 && echo "BUILT: $APP"

#!/bin/bash
# Builds Editally.app, signs it, installs it to ~/Applications and launches it.
# Output is saved to build-log.txt next to this file.
cd "$(dirname "$0")"
LOG=build-log.txt
APP=build/Editally.app
IDENTITY="Editally Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

{
  echo "=== build $(date) ==="
  mkdir -p build
  # Compile directly with swiftc (no Xcode needed; avoids the SwiftPM build-system issue on Swift 6.4).
  if ! swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 \
      Sources/Editally/*.swift -lsqlite3 -o build/Editally-bin 2>&1; then
    echo "BUILD FAILED"; exit 1
  fi

  rm -rf "$APP"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp build/Editally-bin "$APP/Contents/MacOS/Editally"
  cp Resources/Info.plist "$APP/Contents/Info.plist"
  # Custom monochrome menu-bar icons, if any (see Resources/MenuBarIcons/README.md).
  if ls Resources/MenuBarIcons/*.png Resources/MenuBarIcons/*.pdf >/dev/null 2>&1; then
    mkdir -p "$APP/Contents/Resources/MenuBarIcons"
    cp Resources/MenuBarIcons/*.png Resources/MenuBarIcons/*.pdf "$APP/Contents/Resources/MenuBarIcons/" 2>/dev/null
  fi

  # A stable local signing identity keeps macOS's Accessibility permission across rebuilds.
  # Created once; macOS asks for your login password to trust it for code signing.
  if ! security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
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
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
      -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>&1
    LEGACY=""; openssl version | grep -q "^OpenSSL 3" && LEGACY="-legacy"
    openssl pkcs12 -export $LEGACY -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$IDENTITY" \
      -out "$TMP/id.p12" -passout pass:editally 2>&1
    security import "$TMP/id.p12" -k "$KEYCHAIN" -P editally -T /usr/bin/codesign 2>&1
    security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" 2>&1
    rm -rf "$TMP"
  fi

  if codesign --force --sign "$IDENTITY" "$APP" 2>&1; then
    echo "Signed with \"$IDENTITY\""
  else
    echo "Local signing failed; using ad-hoc signing (Accessibility may need re-granting after each build)"
    codesign --force --sign - "$APP" 2>&1
  fi

  pkill -x Editally 2>/dev/null
  pkill -x EditorTime 2>/dev/null   # old working name
  rm -rf ~/Applications/EditorTime.app
  sleep 1
  mkdir -p ~/Applications
  rm -rf ~/Applications/Editally.app
  cp -R "$APP" ~/Applications/
  open ~/Applications/Editally.app && echo "INSTALLED AND LAUNCHED: ~/Applications/Editally.app"
} 2>&1 | tee "$LOG"

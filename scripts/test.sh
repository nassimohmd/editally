#!/bin/bash
# Tests for the Mac app, on throwaway data. The server has its own (server/README.md).
cd "$(dirname "$0")/.."
scripts/fetch-sparkle.sh || exit 1
mkdir -p build
swiftc -Onone -D TESTS -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 \
  -F Vendor -framework Sparkle -Xlinker -rpath -Xlinker "$PWD/Vendor" \
  Sources/Trimtime/*.swift Tests/*.swift -lsqlite3 -o build/trimtime-tests || exit 1
build/trimtime-tests

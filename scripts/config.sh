# Where Trimtime looks for updates. The repository must be public so your friends' copies can
# read it. Releases are uploaded to its GitHub Releases page (see scripts/release.sh).
GITHUB_REPO="nassimohmd/editally"
FEED_URL="https://github.com/$GITHUB_REPO/releases/latest/download/appcast.xml"

# Signing identity for the app. A stable identity keeps macOS's Accessibility permission across
# updates; without it, builds are signed ad hoc and each update asks for the permission again.
IDENTITY="Trimtime Local Signing"
SPARKLE_VERSION="2.11.0"

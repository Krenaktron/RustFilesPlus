#!/bin/bash
# Krenaktron fork: makes macos/build/RustFilesPlus-<version>.dmg from the app build.sh made, and installs the app
# from it in /Applications (replacing the copy there), so System Settings lists it under
# Privacy & Security like any other app. Run after build.sh:
#   bash macos/build.sh release && bash macos/install.sh
# --dmg-only: makes the DMG and installs nothing.
# --release: names the DMG for the version being published (docs/RELEASING.md). Without it, once a
# version has been published (releases/<version>/SHA256.txt exists) the DMG is
# RustFilesPlus-<version>-dev.dmg, so a later build never replaces the published one (2026-12-13).
set -euo pipefail
cd "$(dirname "$0")/.."

DMG_ONLY=0 RELEASE=0
for arg in "$@"; do
    case "$arg" in
        --dmg-only) DMG_ONLY=1 ;;
        --release) RELEASE=1 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

APP=macos/build/RustFilesPlus.app
VERSION="$(cat macos/VERSION)"
DMG="macos/build/RustFilesPlus-$VERSION.dmg"
if [ "$RELEASE" = 0 ] && [ -f "releases/$VERSION/SHA256.txt" ]; then
    DMG="macos/build/RustFilesPlus-$VERSION-dev.dmg"
fi
DEST=/Applications/RustFilesPlus.app
# the app's name before it was RustFilesPlus (the same app: replaced)
OLD=/Applications/rustyfiles.app
[ -d "$APP" ] || { echo "no $APP: run bash macos/build.sh release first" >&2; exit 1; }

# The DMG: the app and a link to Applications, to drag it there (a compressed, read-only image).
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/RustFilesPlus.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG" macos/build/rustyfiles.dmg
hdiutil create -quiet -volname "RustFilesPlus $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
echo "$DMG"
[ "$DMG_ONLY" = 1 ] && exit 0

# Installs from the DMG: quits the app if it runs, replaces the copy in /Applications, opens it.
# (before 1.0 the app had rustyfiles' id, com.rustyfiles.mac)
for id in com.krenaktron.rustfilesplus com.rustyfiles.mac; do osascript -e "quit app id \"$id\"" 2>/dev/null || true; done
for _ in $(seq 1 20); do pgrep -f "\.app/Contents/MacOS/RustyFiles$" >/dev/null || break; sleep 0.5; done
MNT="$(mktemp -d)"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MNT" "$DMG"
rm -rf "$DEST" "$OLD"
ditto "$MNT/RustFilesPlus.app" "$DEST"
hdiutil detach -quiet "$MNT"
rmdir "$MNT" 2>/dev/null || true
# the build folder's copy out of Launch Services, so "Open with" and Settings show only this one,
# and then deleted: the DMG holds the same app, and Spotlight and Launchpad listed both (2026-12-13)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$APP" 2>/dev/null || true
rm -rf "$APP"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
codesign --verify --strict "$DEST"
open "$DEST"
echo "$DEST"

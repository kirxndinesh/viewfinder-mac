#!/bin/bash
# Packages Viewfinder for download: one app for Apple silicon and Intel, in a disk image with an
# Applications shortcut to drag it onto. Signed ad hoc like build-app.sh, not notarized, so on
# first open macOS asks the user to allow it in System Settings → Privacy & Security.
# Usage: Tools/make-dmg.sh   → build/Viewfinder-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
APP="build/Viewfinder.app"
DMG="build/Viewfinder-$VERSION.dmg"

# The app for this Mac's architecture, then the other slice, joined into one binary.
./build-app.sh release
INTEL="x86_64-apple-macosx14.0"
ARM="arm64-apple-macosx14.0"
swift build -c release --product ZRRemote --triple "$INTEL"
swift build -c release --product ZRRemote --triple "$ARM"
lipo -create \
  "$(swift build -c release --triple "$ARM" --show-bin-path)/ZRRemote" \
  "$(swift build -c release --triple "$INTEL" --show-bin-path)/ZRRemote" \
  -output "$APP/Contents/MacOS/ZRRemote"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"
lipo -info "$APP/Contents/MacOS/ZRRemote"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Viewfinder.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Viewfinder $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "Built $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"

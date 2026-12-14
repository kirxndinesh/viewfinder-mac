#!/bin/bash
# Builds "Viewfinder.app" with the Swift command line tools (no Xcode needed) and signs it ad hoc.
# Usage: ./build-app.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG" --product ZRRemote
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="build/Viewfinder.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/ZRRemote" "$APP/Contents/MacOS/ZRRemote"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi
# The licence, and the notices for code adapted from OpenCine (Apache-2.0).
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"

# Ad-hoc signature: enough for this Mac. macOS asks once for Local Network access on first connect.
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Built $(pwd)/$APP"
# The app was called "ZR Remote" before. Same bundle ID, so pairing and settings carry over.
if [ -d "build/ZR Remote.app" ]; then
  echo "The old build/ZR Remote.app is still here. Quit it and delete it once Viewfinder works for you."
fi

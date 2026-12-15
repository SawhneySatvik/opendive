#!/bin/bash
# Builds OpenDive.app from the SwiftPM package.
#   scripts/build-app.sh [debug|release]
# Signing: set OPENDIVE_SIGN_IDENTITY to a codesigning identity (recommended: a stable identity keeps
# macOS privacy grants across rebuilds). Without it the app is signed ad hoc, and macOS may ask for
# permissions again after every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
swift build -c "$CONFIG" --product OpenDiveApp
BIN="$(swift build -c "$CONFIG" --show-bin-path)/OpenDiveApp"
APP="build/OpenDive.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/OpenDive"
cp Resources/Info.plist "$APP/Contents/Info.plist"
IDENTITY="${OPENDIVE_SIGN_IDENTITY:--}"
TIMESTAMP=--timestamp=none
if [[ "$IDENTITY" != "-" ]]; then TIMESTAMP=--timestamp; fi
codesign --force --options runtime "$TIMESTAMP" --entitlements Resources/OpenDive.entitlements --sign "$IDENTITY" "$APP" >/dev/null
echo "Built $APP (signed: $([ "$IDENTITY" = "-" ] && echo "ad hoc" || echo "with configured identity"))"

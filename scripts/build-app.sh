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
mkdir -p build
STAGE="$(mktemp -d build/stage.XXXXXX)"
APP="$STAGE/OpenDive.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/OpenDive"
if [[ "$CONFIG" == "release" ]]; then
    # SwiftPM's debug symbols include the builder's absolute source paths.
    xcrun strip -S "$APP/Contents/MacOS/OpenDive"
fi
swift scripts/make-icon.swift "$STAGE/OpenDive.iconset"
iconutil -c icns "$STAGE/OpenDive.iconset" -o "$APP/Contents/Resources/OpenDive.icns"
find "$STAGE/OpenDive.iconset" -name 'icon_*.png' -delete
rmdir "$STAGE/OpenDive.iconset"
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
IDENTITY="${OPENDIVE_SIGN_IDENTITY:--}"
TIMESTAMP=--timestamp=none
if [[ "$IDENTITY" != "-" ]]; then TIMESTAMP=--timestamp; fi
codesign --force --options runtime "$TIMESTAMP" --entitlements Resources/OpenDive.entitlements --sign "$IDENTITY" "$APP" >/dev/null
codesign --verify --strict "$APP"
DEST=build/OpenDive.app
if [[ -e "$DEST" ]]; then
    mv "$DEST" "$STAGE/previous.app"
fi
if ! mv "$APP" "$DEST"; then
    if [[ -e "$STAGE/previous.app" ]]; then mv "$STAGE/previous.app" "$DEST"; fi
    exit 1
fi
if [[ -d "$STAGE/previous.app" ]]; then
    # Remove only the previously generated bundle in this invocation's temporary directory.
    rm -rf "$STAGE/previous.app"
fi
rmdir "$STAGE"
echo "Built $DEST (signed: $([ "$IDENTITY" = "-" ] && echo "ad hoc" || echo "with configured identity"))"

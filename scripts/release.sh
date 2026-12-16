#!/bin/bash
# Run on a dedicated signing Mac with a Developer ID and notarytool Keychain profile.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${OPENDIVE_SIGN_IDENTITY:?Developer ID Application identity required}"
: "${OPENDIVE_NOTARY_PROFILE:?notarytool Keychain profile required}"
: "${GITHUB_REPOSITORY:?owner/repository required}"
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
[[ "$GITHUB_REF_NAME" == "v$version" && "$OPENDIVE_SIGN_IDENTITY" != "-" ]]
[[ "$GITHUB_REPOSITORY" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]]
[[ "$(uname -m)" == arm64 ]]
scripts/build-app.sh release
app=build/OpenDive.app
codesign --verify --strict --verbose=2 "$app"
codesign -dv --verbose=4 "$app" 2>&1 | grep '^Authority=Developer ID Application:'
# Staple the app before creating either distribution artifact.
scripts/package-zip.sh
xcrun notarytool submit build/OpenDive-macOS.zip --keychain-profile "$OPENDIVE_NOTARY_PROFILE" --wait
xcrun stapler staple "$app"
xcrun stapler validate "$app"
scripts/package-zip.sh
dmg="OpenDive-$version-arm64.dmg"
stage=$(mktemp -d build/dmg.XXXXXX)
ditto "$app" "$stage/OpenDive.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -volname OpenDive -srcfolder "$stage" -format UDZO "build/$dmg"
codesign --timestamp --sign "$OPENDIVE_SIGN_IDENTITY" "build/$dmg"
xcrun notarytool submit "build/$dmg" --keychain-profile "$OPENDIVE_NOTARY_PROFILE" --wait
xcrun stapler staple "build/$dmg"
xcrun stapler validate "build/$dmg"
cd build
shasum -a 256 "$dmg" > "$dmg.sha256"
hash=$(cut -d' ' -f1 "$dmg.sha256")
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$hash/g" -e "s|@REPO@|$GITHUB_REPOSITORY|g" ../Resources/opendive.rb.in > opendive.rb
ruby -c opendive.rb

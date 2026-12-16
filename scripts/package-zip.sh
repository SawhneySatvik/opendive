#!/bin/bash
# Package exactly the verified app. Always replace the archive to avoid stale entries.
set -euo pipefail
cd "$(dirname "$0")/../build"
codesign --verify --strict OpenDive.app
stage=$(mktemp -d zip.XXXXXX)
zip=OpenDive-macOS.zip
ditto -c -k --keepParent OpenDive.app "$stage/$zip"
unzip -tq "$stage/$zip"
mv "$stage/$zip" "$zip"
rmdir "$stage"
shasum -a 256 "$zip" > "$zip.sha256"
shasum -a 256 -c "$zip.sha256"

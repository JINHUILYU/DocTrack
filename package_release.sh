#!/bin/bash
set -eu
cd "$(dirname "$0")"

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
ZIP_NAME="DocTrack-v${VERSION}-macOS-universal.zip"

./build.sh --universal

mkdir -p dist
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "build/DocTrack.app" "dist/${ZIP_NAME}"

(
    cd dist
    shasum -a 256 "${ZIP_NAME}" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)

echo "Packaged universal release: dist/${ZIP_NAME} and dist/SHA256SUMS.txt"

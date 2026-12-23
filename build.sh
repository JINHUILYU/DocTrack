#!/bin/bash
set -eu
cd "$(dirname "$0")"

UNIVERSAL=0
if [[ "${1:-}" == "--universal" ]]; then
    UNIVERSAL=1
fi

app="build/DocTrack.app"
mkdir -p "$app/Contents/MacOS" \
         "$app/Contents/Resources/zh-Hans.lproj" \
         "$app/Contents/Resources/en.lproj" \
         build/App.iconset

swift Sources/IconGenerator.swift
iconutil -c icns build/App.iconset -o "$app/Contents/Resources/DocTrack.icns"
cp Info.plist "$app/Contents/Info.plist"

cat > "$app/Contents/Resources/zh-Hans.lproj/InfoPlist.strings" <<'EOF'
CFBundleName = "文档版本管理";
CFBundleDisplayName = "文档版本管理";
EOF

cat > "$app/Contents/Resources/en.lproj/InfoPlist.strings" <<'EOF'
CFBundleName = "DocTrack";
CFBundleDisplayName = "DocTrack";
EOF

APP_SOURCES=(
    Sources/ZipArchive.swift
    Sources/XMLHelpers.swift
    Sources/TextDiff.swift
    Sources/DocxParser.swift
    Sources/DocxDiffEngine.swift
    Sources/SpreadsheetParser.swift
    Sources/SpreadsheetDiffEngine.swift
    Sources/GitService.swift
    Sources/SnapshotWatcher.swift
    Sources/HTMLReportExporter.swift
    Sources/DemoGenerator.swift
    Sources/Updater.swift
    Sources/AppViewModel.swift
    Sources/DiffViews.swift
    Sources/DocTrackApp.swift
)

if [[ "$UNIVERSAL" -eq 1 ]]; then
    swiftc -O \
        -parse-as-library \
        -target "arm64-apple-macos13.0" \
        -lz \
        "${APP_SOURCES[@]}" \
        -o "build/DocTrack-arm64"

    swiftc -O \
        -parse-as-library \
        -target "x86_64-apple-macos13.0" \
        -lz \
        "${APP_SOURCES[@]}" \
        -o "build/DocTrack-x86_64"

    lipo -create -output "$app/Contents/MacOS/DocTrack" \
        "build/DocTrack-arm64" \
        "build/DocTrack-x86_64"
else
    swiftc -O \
        -parse-as-library \
        -target "$(uname -m)-apple-macos13.0" \
        -lz \
        "${APP_SOURCES[@]}" \
        -o "$app/Contents/MacOS/DocTrack"
fi

codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built and signed: $app"

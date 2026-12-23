#!/bin/bash
set -eu
cd "$(dirname "$0")"

mkdir -p build

ENGINE_SOURCES=(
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
    Tests/TestMain.swift
)

swiftc \
    -parse-as-library \
    -target "$(uname -m)-apple-macos13.0" \
    -lz \
    "${ENGINE_SOURCES[@]}" \
    -o build/DocTrackTests

./build/DocTrackTests

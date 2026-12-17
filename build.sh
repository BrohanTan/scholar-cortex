#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
build="$PWD/.build"
mkdir -p "$build/tmp" "$build/module-cache"
export TMPDIR="$build/tmp"
export MACOSX_DEPLOYMENT_TARGET=13.0

app="$PWD/Scholar Cortex.app"
stage="$build/Scholar Cortex.app"
mkdir -p "$stage/Contents/MacOS"
cp Info.plist "$stage/Contents/Info.plist"
swiftc -O -module-cache-path "$build/module-cache" -o "$stage/Contents/MacOS/PaperDrop" \
  PaperDropApp.swift Importer.swift ZoteroClient.swift PaperLibrary.swift TranslationView.swift TranslationDownloads.swift ChatGPTView.swift ChromeBridge.swift
codesign --force --sign - "$stage"
mkdir -p "$app/Contents/MacOS"
cp "$stage/Contents/Info.plist" "$app/Contents/Info.plist"
mv -f "$stage/Contents/MacOS/PaperDrop" "$app/Contents/MacOS/PaperDrop"
codesign --force --sign - "$app"

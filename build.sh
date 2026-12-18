#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
build="$PWD/.build"
mkdir -p "$build/tmp" "$build/module-cache"
export TMPDIR="$build/tmp"
export MACOSX_DEPLOYMENT_TARGET=13.0

app="$PWD/Scholar Cortex.app"
stage="$build/Scholar Cortex.app"
rm -rf "$stage"
mkdir -p "$stage/Contents/MacOS" "$stage/Contents/Resources"
cp Info.plist "$stage/Contents/Info.plist"
cp Resources/AppIcon.icns "$stage/Contents/Resources/AppIcon.icns"
swiftc -O -module-cache-path "$build/module-cache" -o "$stage/Contents/MacOS/PaperDrop" \
  PaperDropApp.swift Importer.swift ZoteroClient.swift PaperLibrary.swift TranslationView.swift TranslationDownloads.swift ChatGPTView.swift ChromeBridge.swift
codesign --force --sign - "$stage"
rm -rf "$app"
cp -R "$stage" "$app"
codesign --force --sign - "$app"

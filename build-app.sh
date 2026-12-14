#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

upstream=.benchmark/silent-flow
sources="$upstream/Sources/SilentFlow"
app=.build/SilentDictation.app

if [[ ! -f "$sources/FaceTracker.swift" || ! -f "$sources/MouthCropper.swift" ]]; then
    echo "Run bash setup-benchmark.sh first." >&2
    exit 1
fi

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/module-cache
swiftc -swift-version 5 -target arm64-apple-macosx15.0 -O \
    -module-cache-path .build/module-cache \
    macos/*.swift "$sources/FaceTracker.swift" "$sources/MouthCropper.swift" \
    -o "$app/Contents/MacOS/SilentDictation"
cp macos/Info.plist "$app/Contents/Info.plist"
cp macos/SilentDictation.icns "$app/Contents/Resources/"
plutil -insert SilentDictationWorkspace -string "$PWD" "$app/Contents/Info.plist"
codesign --force --sign - "$app" >/dev/null
echo "Built $app"

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
app="build/FinderCmdX.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
cp Resources/FinderCmdX.icns "$app/Contents/Resources/"
swiftc -module-cache-path build/ModuleCache -target arm64-apple-macos27.2 -O Sources/FinderCmdX.swift -o "$app/Contents/MacOS/FinderCmdX"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")"
app="build/FinderCmdX.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
for localization in Resources/*.lproj; do
    mkdir -p "$app/Contents/Resources/${localization##*/}"
    cp "$localization/Localizable.strings" "$app/Contents/Resources/${localization##*/}/"
done
icon_build=$(mktemp -d "$PWD/build/icon.XXXXXX")
trap 'rm -rf "$icon_build"' EXIT
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$icon_build" \
    --app-icon AppIcon --platform macosx --target-device mac \
    --minimum-deployment-target 27.2 --output-format human-readable-text \
    --output-partial-info-plist "$icon_build/icon.plist"
cp "$icon_build/AppIcon.icns" "$icon_build/Assets.car" "$app/Contents/Resources/"
plutil -replace CFBundleIconFile -string AppIcon "$app/Contents/Info.plist"
plutil -replace CFBundleIconName -string AppIcon "$app/Contents/Info.plist"
xcrun swiftc -module-cache-path build/ModuleCache -target arm64-apple-macos27.2 -O Sources/FinderCmdX.swift -o "$app/Contents/MacOS/FinderCmdX"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

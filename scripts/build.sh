#!/bin/sh
# Builds dist/Switchboard.app from source. Nothing is downloaded.
set -eu
cd "$(dirname "$0")/.."
swift build -c release
bin="$(swift build -c release --show-bin-path)/switchboard"
app=dist/Switchboard.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/switchboard"
cp Resources/Info.plist "$app/Contents/Info.plist"
"$bin" _render-icon --color "#3E63DD" --icon rectangle.stack.fill --out "$app/Contents/Resources/AppIcon.icns"
plutil -lint "$app/Contents/Info.plist" >/dev/null
# Ad-hoc signature with the hardened runtime (blocks code injection through DYLD_* variables).
codesign --force --sign - --options runtime --entitlements Resources/Switchboard.entitlements "$app"
codesign --verify --strict "$app"
echo "Built $app"

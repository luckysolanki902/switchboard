#!/bin/sh
# Removes the app, launchers, CLI link and link routing. Keeps every profile's data.
set -eu
dest="$HOME/Applications/Switchboard.app"
link="$HOME/.local/bin/switchboard"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

installed=false
if [ ! -L "$dest" ] && [ "$(defaults read "$dest/Contents/Info.plist" CFBundleIdentifier 2>/dev/null)" = local.switchboard.app ]; then
  installed=true
fi
if [ "$installed" = true ] && [ -x "$dest/Contents/MacOS/switchboard" ]; then
  "$dest/Contents/MacOS/switchboard" login-item off >/dev/null 2>&1 || true
  "$dest/Contents/MacOS/switchboard" routing off || true
fi
osascript -e 'quit app id "local.switchboard.app"' >/dev/null 2>&1 || true
for l in "$HOME/Applications/Switchboard"/*.app; do
  [ -d "$l" ] && [ ! -L "$l" ] || continue
  case "$(defaults read "$l/Contents/Info.plist" CFBundleIdentifier 2>/dev/null)" in
    local.switchboard.launcher.*) "$lsregister" -u "$l" 2>/dev/null || true; rm -rf "$l" ;;
  esac
done
rmdir "$HOME/Applications/Switchboard" 2>/dev/null || true
if [ -L "$link" ] && [ "$(readlink "$link")" = "$dest/Contents/MacOS/switchboard" ]; then
  rm "$link"
fi
[ "$installed" = true ] && { "$lsregister" -u "$dest" 2>/dev/null || true; rm -rf "$dest"; }
echo "Switchboard removed. Profile data is kept in: $HOME/Library/Application Support/Switchboard"

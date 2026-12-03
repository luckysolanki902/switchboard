#!/bin/sh
# Builds and installs Switchboard for the current user only. No sudo, no downloads.
set -eu
cd "$(dirname "$0")/.."
dest="$HOME/Applications/Switchboard.app"
link="$HOME/.local/bin/switchboard"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

if [ -L "$dest" ] || { [ -e "$dest" ] && [ "$(defaults read "$dest/Contents/Info.plist" CFBundleIdentifier 2>/dev/null)" != local.switchboard.app ]; }; then
  echo "$dest exists and is not Switchboard; not replacing it." >&2; exit 1
fi
if [ -L "$link" ]; then
  if [ "$(readlink "$link")" != "$dest/Contents/MacOS/switchboard" ]; then
    echo "$link points somewhere else; move it before installing Switchboard." >&2; exit 1
  fi
elif [ -e "$link" ]; then
  echo "$link exists; move it before installing Switchboard." >&2; exit 1
fi

sh scripts/build.sh
osascript -e 'quit app id "local.switchboard.app"' >/dev/null 2>&1 || true
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
rm -rf "$dest"
ditto dist/Switchboard.app "$dest"
"$lsregister" -f "$dest"
ln -sfn "$dest/Contents/MacOS/switchboard" "$link"

"$link" setup
"$link" app
cat <<MSG

Switchboard is installed and running in the menu bar.
  CLI:        $link   (add ~/.local/bin to PATH if needed)
  Shortcuts:  add this line to ~/.zshrc:  eval "\$(switchboard shell-init)"
  Health:     switchboard doctor
MSG

#!/bin/bash
# Builds the app, puts it in ~/Applications, adds its hooks to Claude Code and starts it.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh "$@"

DEST="$HOME/Applications/ClaudeTouchBar.app"
mkdir -p "$HOME/Applications"
# Stop a running copy first so the binary can be replaced.
pkill -x ClaudeTouchBar 2>/dev/null && sleep 1 || true
rm -rf "$DEST"
cp -R build/ClaudeTouchBar.app "$DEST"

"$DEST/Contents/MacOS/ctb" install
open -g "$DEST"

cat <<NOTE

ClaudeTouchBar is running (look for the sparkle in the menu bar).

One thing only you can do: to let a tap type a slash command, enable ClaudeTouchBar under
System Settings > Privacy & Security > Accessibility. The menu bar item has a shortcut to it.
Live activity, usage and Yes/No questions work without that permission.
NOTE

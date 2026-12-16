#!/bin/bash
# Removes the hooks from Claude Code, stops the app and deletes it.
set -euo pipefail

DEST="$HOME/Applications/ClaudeTouchBar.app"
if [[ -x "$DEST/Contents/MacOS/ctb" ]]; then
  "$DEST/Contents/MacOS/ctb" uninstall
else
  echo "Helper not found at $DEST; remove the '# claude-touchbar' entries from ~/.claude/settings.json by hand."
fi
pkill -x ClaudeTouchBar 2>/dev/null || true
rm -rf "$DEST" "$HOME/Library/Application Support/ClaudeTouchBar"
echo "ClaudeTouchBar removed."

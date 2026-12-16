#!/bin/bash
# Builds build/ClaudeTouchBar.app: the background app plus the `ctb` helper Claude Code's hooks run.
#
#   scripts/build-app.sh              build for this Mac
#   scripts/build-app.sh --universal  build for both Intel and Apple silicon
set -euo pipefail
cd "$(dirname "$0")/.."

FLAGS=(-c release)
if [[ "${1:-}" == "--universal" ]]; then
  FLAGS+=(--arch arm64 --arch x86_64)
fi

swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)"
VERSION="$("$BIN/ctb" version)"

APP="build/ClaudeTouchBar.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN/ClaudeTouchBar" "$BIN/ctb" "$APP/Contents/MacOS/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>io.github.fazal-khan05.claudetouchbar</string>
  <key>CFBundleName</key><string>ClaudeTouchBar</string>
  <key>CFBundleDisplayName</key><string>ClaudeTouchBar</string>
  <key>CFBundleExecutable</key><string>ClaudeTouchBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <!-- A background app: no Dock icon, no windows. -->
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run locally. macOS ties the Accessibility permission to this
# signature, so the permission has to be granted again after every rebuild.
codesign --force --sign - --identifier io.github.fazal-khan05.claudetouchbar "$APP/Contents/MacOS/ctb"
codesign --force --sign - --identifier io.github.fazal-khan05.claudetouchbar "$APP"

echo "Built $APP (version $VERSION)"

#!/bin/bash
# Installs the app built by build.sh (dist/Emend.app) as /Applications/Emend.app and starts it.
#
#   SKIP_DMG=1 ./build.sh && scripts/install.sh
#
# It quits the running copy first, and refuses to replace an app that isn't this one (another bundle identifier, such
# as the released Emend): move that one away yourself.
set -euo pipefail
cd "$(dirname "$0")/.."
SRC=dist/Emend.app
DEST=/Applications/Emend.app
[ -d "$SRC" ] || { echo "No $SRC. Build first: SKIP_DMG=1 ./build.sh" >&2; exit 1; }
bundle_id() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }
ID="$(bundle_id "$SRC")"
if [ -d "$DEST" ] && [ "$(bundle_id "$DEST")" != "$ID" ]; then
  echo "$DEST is a different app ($(bundle_id "$DEST")), not this build ($ID). Move it away first." >&2; exit 1
fi
# Quit this app wherever it runs from (Applications or dist/), so its settings and stats are saved. Other apps with the
# same name are left alone.
running() { pgrep -f "^($DEST|$PWD/$SRC)/Contents/MacOS/Emend" >/dev/null; }
if running; then
  osascript -e "tell application id \"$ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do running || break; sleep 0.2; done
  if running; then pkill -f "^($DEST|$PWD/$SRC)/Contents/MacOS/Emend" || true; sleep 0.5; fi
fi
rm -rf "$DEST"
ditto "$SRC" "$DEST"
open "$DEST"
echo "Installed $DEST ($ID, version $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DEST/Contents/Info.plist")) and started it."

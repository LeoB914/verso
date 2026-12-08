#!/bin/bash
# Build a DMG with a branded drag-to-Applications window.
# Usage: scripts/create-dmg.sh /path/to/Verso.app output/Verso-1.2.0.dmg
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: $0 /path/to/Verso.app output.dmg" >&2
    exit 64
fi

APP_PATH=$1
OUTPUT=$2
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
BACKGROUND="$SCRIPT_DIR/dmg-background.png"
VOLUME_NAME="Verso"

[[ -d "$APP_PATH" ]] || { echo "App not found: $APP_PATH" >&2; exit 66; }
[[ -f "$BACKGROUND" ]] || { echo "DMG background not found: $BACKGROUND" >&2; exit 66; }

WORK=$(mktemp -d)
# Finder names the disk after the mount point, so keep the branded volume name here.
MOUNTPOINT="$WORK/$VOLUME_NAME"
RW_DMG="$WORK/verso-rw.dmg"
cleanup() {
    if mount | grep " on $MOUNTPOINT " >/dev/null; then
        hdiutil detach -force -quiet "$MOUNTPOINT" || true
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$WORK/dmg/.background" "$MOUNTPOINT" "$(dirname "$OUTPUT")"
cp -R "$APP_PATH" "$WORK/dmg/Verso.app"
ln -s /Applications "$WORK/dmg/Applications"
cp "$BACKGROUND" "$WORK/dmg/.background/background.png"

hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$WORK/dmg" \
    -ov -format UDRW -fs HFS+ "$RW_DMG"
hdiutil attach -quiet -readwrite -noverify -noautoopen \
    -mountpoint "$MOUNTPOINT" "$RW_DMG"

# Finder stores the window layout and background in .DS_Store on the image.
for _ in {1..10}; do
    if osascript -e "tell application \"Finder\" to exists disk \"$VOLUME_NAME\"" 2>/dev/null | grep -q true; then
        break
    fi
    sleep 1
done
osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLUME_NAME"
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {100, 100, 820, 540}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 96
        set text size of viewOptions to 12
        set label position of viewOptions to bottom
        set shows item info of viewOptions to false
        set background picture of viewOptions to file ".background:background.png"
        set position of item "Verso.app" of container window to {180, 240}
        set position of item "Applications" of container window to {540, 240}
        close
        open
        delay 1
        update without registering applications
        delay 2
    end tell
end tell
APPLESCRIPT

sync
hdiutil detach -quiet "$MOUNTPOINT"
hdiutil convert -quiet "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$OUTPUT"
echo "Created $OUTPUT"
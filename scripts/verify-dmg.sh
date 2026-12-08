#!/bin/bash
# Structural checks for a Verso DMG. CI passes --require-universal.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 path/to/Verso.dmg [--require-universal]" >&2
    exit 64
fi

DMG=$1
REQUIRE_UNIVERSAL=${2:-}
[[ -f "$DMG" ]] || { echo "DMG not found: $DMG" >&2; exit 66; }

WORK=$(mktemp -d)
MOUNTPOINT="$WORK/Verso"
cleanup() {
    hdiutil detach -force -quiet "$MOUNTPOINT" 2>/dev/null || true
    rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT
mkdir -p "$MOUNTPOINT"

hdiutil verify "$DMG" >/dev/null
hdiutil attach -quiet -readonly -noverify -noautoopen -mountpoint "$MOUNTPOINT" "$DMG"

APP="$MOUNTPOINT/Verso.app"
[[ -x "$APP/Contents/MacOS/Verso" ]] || { echo "Verso.app is missing its executable" >&2; exit 65; }
[[ -L "$MOUNTPOINT/Applications" ]] || { echo "Applications symlink is missing" >&2; exit 65; }
[[ -f "$MOUNTPOINT/.background/background.png" ]] || { echo "DMG background is missing" >&2; exit 65; }
[[ -f "$MOUNTPOINT/.DS_Store" ]] || { echo "Finder layout (.DS_Store) is missing" >&2; exit 65; }

if [[ "$REQUIRE_UNIVERSAL" == "--require-universal" ]]; then
    ARCHES=$(lipo -info "$APP/Contents/MacOS/Verso")
    grep -q "x86_64" <<<"$ARCHES" || { echo "Intel slice missing: $ARCHES" >&2; exit 65; }
    grep -q "arm64" <<<"$ARCHES" || { echo "Apple Silicon slice missing: $ARCHES" >&2; exit 65; }
fi

hdiutil detach -quiet "$MOUNTPOINT"
echo "DMG verified: $DMG"
#!/bin/sh
# Package a signed app into a signed, compressed disk image with a
# drag-to-install Applications link.
set -e
cd "$(dirname "$0")/.."

if [ "$#" -ne 3 ]; then
    echo "usage: scripts/dmg.sh INPUT.app OUTPUT.dmg IDENTITY" >&2
    exit 2
fi

APP="$1"
OUTPUT="$2"
IDENTITY="$3"

case "$OUTPUT" in
    *.dmg) ;;
    *)
        echo "output must end in .dmg: $OUTPUT" >&2
        exit 2
        ;;
esac

if [ ! -d "$APP" ]; then
    echo "missing app bundle: $APP" >&2
    exit 1
fi

codesign --verify --strict "$APP"

VOLNAME=$(defaults read "$(cd "$APP" && pwd)/Contents/Info.plist" CFBundleName)
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/otis-dmg.XXXXXX")
trap 'rm -rf "$ROOT"' EXIT

cp -R "$APP" "$ROOT/"
ln -s /Applications "$ROOT/Applications"

rm -f "$OUTPUT"
hdiutil create -quiet -srcfolder "$ROOT" -volname "$VOLNAME" \
    -fs HFS+ -format UDZO -imagekey zlib-level=9 "$OUTPUT"

codesign --force --sign "$IDENTITY" --timestamp "$OUTPUT"
codesign --verify --strict "$OUTPUT"
echo "packaged $OUTPUT (volume: $VOLNAME, signed: $IDENTITY)"

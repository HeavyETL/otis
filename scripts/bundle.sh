#!/bin/sh
# Assemble and sign an app bundle for a caller pipeline.
set -e
cd "$(dirname "$0")/.."

if [ "$#" -ne 6 ]; then
    echo "usage: scripts/bundle.sh INPUT OUTPUT.app VERSION BUILD IDENTITY MODE" >&2
    exit 2
fi

BIN="$1"
OUTPUT="$2"
VERSION="$3"
BUILD="$4"
IDENTITY="$5"
MODE="$6"
ENTITLEMENTS="scripts/Otis.entitlements"
CMLX_BUNDLE="$(dirname "$BIN")/mlx-swift_Cmlx.bundle"
SPARKLE_SOURCE="$(dirname "$BIN")/Sparkle.framework"
if [ ! -d "$SPARKLE_SOURCE" ]; then
    SPARKLE_SOURCE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/\
macos-arm64_x86_64/Sparkle.framework"
fi
if [ ! -d "$SPARKLE_SOURCE" ]; then
    SPARKLE_TOOLS=$(scripts/sparkle.sh tools)
    SPARKLE_SOURCE="$(dirname "$SPARKLE_TOOLS")/Sparkle.framework"
fi

case "$OUTPUT" in
    *.app) ;;
    *)
        echo "output must end in .app: $OUTPUT" >&2
        exit 2
        ;;
esac

case "$MODE" in
    staging)
        SIGN_FLAGS=
        APP_ENTITLEMENTS=
        BUNDLE_ID="dev.szup.otis.staging"
        BUNDLE_NAME="Otis Staging"
        MICROPHONE_USAGE="Otis Staging records while you hold the hotkey and \
transcribes on-device."
        ;;
    prod)
        SIGN_FLAGS="--timestamp --options runtime"
        APP_ENTITLEMENTS="--entitlements $ENTITLEMENTS"
        BUNDLE_ID="dev.szup.otis"
        BUNDLE_NAME="Otis"
        MICROPHONE_USAGE="Otis records while you hold the hotkey and \
transcribes on-device."
        SPARKLE_FEED=$(jq -er \
            '.sparkle.feedURL | select(type == "string" and length > 0)' \
            release.json)
        SPARKLE_KEY=$(jq -er \
            '.sparkle.publicEDKey | select(type == "string" and length > 0)' \
            release.json)
        ;;
    *)
        echo "signing mode must be staging or prod: $MODE" >&2
        exit 2
        ;;
esac

if [ ! -f "$BIN" ]; then
    echo "missing $BIN (run: swift build -c release)" >&2
    exit 1
fi

if [ ! -d "$CMLX_BUNDLE" ]; then
    echo "missing $CMLX_BUNDLE (run: scripts/build-metallib.sh)" >&2
    echo "(MLX needs its GPU kernels alongside the binary; swift build can't produce them)" >&2
    exit 1
fi
if [ ! -d "$SPARKLE_SOURCE" ]; then
    echo "missing Sparkle.framework" >&2
    exit 1
fi

if ! security find-identity -v -p codesigning | grep -q "\"$IDENTITY\""; then
    echo "signing identity '$IDENTITY' not found in keychain" >&2
    echo "(set OTIS_SIGN_IDENTITY to override)" >&2
    exit 1
fi

rm -rf "$OUTPUT"
mkdir -p "$OUTPUT/Contents/MacOS" "$OUTPUT/Contents/Resources" \
    "$OUTPUT/Contents/Frameworks"
cp "$BIN" "$OUTPUT/Contents/MacOS/otis"
# MLX finds its kernels via <main bundle>/Contents/Resources/mlx-swift_Cmlx.bundle.
cp -R "$CMLX_BUNDLE" "$OUTPUT/Contents/Resources/mlx-swift_Cmlx.bundle"
# ditto preserves the versioned framework's symlinks and bundle metadata.
ditto "$SPARKLE_SOURCE" "$OUTPUT/Contents/Frameworks/Sparkle.framework"
cp assets/generated/AppIcon.icns "$OUTPUT/Contents/Resources/AppIcon.icns"
cp LICENSE "$OUTPUT/Contents/Resources/LICENSE"
cp -R ThirdPartyLicenses "$OUTPUT/Contents/Resources/ThirdPartyLicenses"
find "$OUTPUT/Contents/Resources/ThirdPartyLicenses" -name .DS_Store -delete
# Swift back-deployment libraries (for example libswiftCompatibilitySpan)
# are linked through @rpath but are absent from older macOS releases. A strong
# link to one that is not embedded aborts launch in dyld on those systems.
SWIFT_LIB_ROOT="$(dirname "$(xcrun --find swiftc)")/../lib"
NEEDS_SWIFT_DYLIBS=0
for LIB in $(otool -L "$BIN" | awk '$1 ~ /^@rpath\/libswift.*\.dylib$/ { print $1 }'); do
    NAME="${LIB#@rpath/}"
    SOURCE=$(ls "$SWIFT_LIB_ROOT"/swift-*/macosx/"$NAME" 2>/dev/null | tail -n 1)
    if [ -z "$SOURCE" ]; then
        echo "no toolchain copy of $NAME to embed" >&2
        exit 1
    fi
    cp "$SOURCE" "$OUTPUT/Contents/Frameworks/$NAME"
    NEEDS_SWIFT_DYLIBS=1
done
cat > "$OUTPUT/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>otis</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>$BUNDLE_ID</string>
	<key>CFBundleName</key>
	<string>$BUNDLE_NAME</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>$VERSION</string>
	<key>CFBundleVersion</key>
	<string>$BUILD</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>$MICROPHONE_USAGE</string>
</dict>
</plist>
EOF
if [ "$MODE" = prod ]; then
    /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $SPARKLE_FEED" \
        "$OUTPUT/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $SPARKLE_KEY" \
        "$OUTPUT/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c \
        "Add :SUVerifyUpdateBeforeExtraction bool true" \
        "$OUTPUT/Contents/Info.plist"
fi
plutil -lint -s "$OUTPUT/Contents/Info.plist"

# Sparkle's nested code is signed inside-out. Preserve each component's shipped
# entitlements while replacing the upstream signature with ours.
SPARKLE="$OUTPUT/Contents/Frameworks/Sparkle.framework"
SPARKLE_COPY=".build/sparkle-copy"
swiftc Sources/otis/Preferences/SettingsCopy.swift \
    scripts/sparkle-copy.swift -o "$SPARKLE_COPY"
"$SPARKLE_COPY" "$SPARKLE"
for NESTED in \
    "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
    "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" \
    "$SPARKLE/Versions/B/Autoupdate" \
    "$SPARKLE/Versions/B/Updater.app"
do
    # shellcheck disable=SC2086
    codesign --force --sign "$IDENTITY" $SIGN_FLAGS \
        --preserve-metadata=entitlements "$NESTED"
done
# shellcheck disable=SC2086
codesign --force --sign "$IDENTITY" $SIGN_FLAGS \
    --preserve-metadata=entitlements "$SPARKLE"
# shellcheck disable=SC2086
codesign --force --sign "$IDENTITY" $SIGN_FLAGS \
    "$OUTPUT/Contents/Resources/mlx-swift_Cmlx.bundle"
if [ "$NEEDS_SWIFT_DYLIBS" = 1 ]; then
    for DYLIB in "$OUTPUT"/Contents/Frameworks/libswift*.dylib; do
        # shellcheck disable=SC2086
        codesign --force --sign "$IDENTITY" $SIGN_FLAGS "$DYLIB"
    done
fi
# APP_ENTITLEMENTS is empty for staging signing and points at the prod-only
# audio-input entitlement otherwise.
# shellcheck disable=SC2086
codesign --force --sign "$IDENTITY" $SIGN_FLAGS $APP_ENTITLEMENTS "$OUTPUT"
codesign --verify --strict "$OUTPUT"
echo "assembled $OUTPUT ($VERSION build $BUILD, signed: $IDENTITY)"

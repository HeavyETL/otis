#!/bin/sh
# Build, sign, notarize, staple, package as a disk image, and verify a release.
set -e
cd "$(dirname "$0")/.."

command -v jq >/dev/null 2>&1 || {
    echo "jq is required" >&2
    exit 1
}

VERSION=$(jq -er '
    .version
    | select(type == "string")
    | select(test("^(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$"))
' release.json) || {
    echo "release.json version must be semantic MAJOR.MINOR.PATCH" >&2
    exit 1
}
BUILD=$(jq -er '
    .build
    | select(type == "number" and . >= 1 and floor == .)
' release.json) || {
    echo "release.json build must be a positive integer" >&2
    exit 1
}
SPARKLE_ACCOUNT=$(jq -er '
    .sparkle.keychainAccount
    | select(type == "string" and length > 0)
' release.json) || {
    echo "release.json Sparkle keychain account is required" >&2
    exit 1
}
SPARKLE_KEY=$(jq -er '
    .sparkle.publicEDKey
    | select(type == "string" and length > 0)
' release.json) || {
    echo "release.json Sparkle public key is required" >&2
    exit 1
}

IDENTITY="Developer ID Application: Stefan Zupancic (L49G7T4RSW)"
if ! security find-identity -v -p codesigning | grep -Fq "\"$IDENTITY\""; then
    echo "signing identity not found: $IDENTITY" >&2
    exit 1
fi
# Check both signing credentials before spending time on a production build.
SPARKLE_TOOLS=$(scripts/sparkle.sh tools)
KEYCHAIN_SPARKLE_KEY=$(
    "$SPARKLE_TOOLS/generate_keys" --account "$SPARKLE_ACCOUNT" -p |
        tr -d '\r\n'
)
if [ "$KEYCHAIN_SPARKLE_KEY" != "$SPARKLE_KEY" ]; then
    echo "Sparkle signing key does not match release.json" >&2
    exit 1
fi

PRODUCTS=.build/prod-xcode
PROD_DIR=.build/prod
RELEASE_DIR=otis-releases
GENERATION="$PROD_DIR/candidate-$VERSION-$BUILD"
OUTPUT="$GENERATION/Otis.app"
SUBMISSION_ZIP="$GENERATION/Otis-notary.zip"
NOTARY_RESULT="$GENERATION/notarization-result.json"
NOTARY_LOG="$GENERATION/notarization-log.json"
CANDIDATE_DMG="$GENERATION/Otis-$VERSION-macos-arm64.dmg"
CANDIDATE_CHECKSUM="$CANDIDATE_DMG.sha256"
DMG_NOTARY_RESULT="$GENERATION/dmg-notarization-result.json"
DMG_NOTARY_LOG="$GENERATION/dmg-notarization-log.json"
FINAL_DMG="$PROD_DIR/Otis-$VERSION-macos-arm64.dmg"
CHECKSUM="$FINAL_DMG.sha256"
LOG=.build/prod-xcodebuild.log
rm -rf "$GENERATION"
mkdir -p "$GENERATION"

echo "build $VERSION ($BUILD)"
if ! xcodebuild -scheme otis -configuration Release \
    -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$PRODUCTS" \
    -skipPackagePluginValidation -skipMacroValidation \
    CLANG_COVERAGE_MAPPING=NO \
    -quiet \
    build > "$LOG" 2>&1; then
    echo "xcodebuild failed:" >&2
    tail -20 "$LOG" >&2
    exit 1
fi

echo "assemble and sign"
scripts/bundle.sh "$PRODUCTS/Build/Products/Release/otis" \
    "$OUTPUT" "$VERSION" "$BUILD" "$IDENTITY" prod
SPARKLE="$OUTPUT/Contents/Frameworks/Sparkle.framework"
for COMPONENT in \
    "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
    "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" \
    "$SPARKLE/Versions/B/Autoupdate" \
    "$SPARKLE/Versions/B/Updater.app" \
    "$SPARKLE"
do
    [ -e "$COMPONENT" ] || {
        echo "missing embedded Sparkle component: $COMPONENT" >&2
        exit 1
    }
    codesign --verify --strict --verbose=2 "$COMPONENT"
done

codesign --verify --deep --strict --verbose=2 "$OUTPUT"
DETAILS=$(codesign --display --verbose=4 "$OUTPUT" 2>&1)
printf '%s\n' "$DETAILS"
printf '%s\n' "$DETAILS" | grep -q '^Runtime Version='
printf '%s\n' "$DETAILS" | grep -q '^Timestamp='

ENTITLEMENTS=$(codesign --display --entitlements :- "$OUTPUT" 2>/dev/null || true)
if printf '%s\n' "$ENTITLEMENTS" | grep -q 'com.apple.security.get-task-allow'; then
    echo "release signature enables get-task-allow" >&2
    exit 1
fi

echo "submit for notarization"
rm -f "$SUBMISSION_ZIP" "$NOTARY_RESULT" "$NOTARY_LOG"
ditto -c -k --keepParent "$OUTPUT" "$SUBMISSION_ZIP"
xcrun notarytool submit "$SUBMISSION_ZIP" \
    --keychain-profile otis-notary \
    --wait \
    --output-format json > "$NOTARY_RESULT"
cat "$NOTARY_RESULT"

STATUS=$(jq -er '.status' "$NOTARY_RESULT")
SUBMISSION_ID=$(jq -er '.id' "$NOTARY_RESULT")
xcrun notarytool log "$SUBMISSION_ID" \
    --keychain-profile otis-notary \
    "$NOTARY_LOG"
if [ "$STATUS" != "Accepted" ]; then
    echo "notarization failed: $STATUS ($SUBMISSION_ID)" >&2
    exit 1
fi

echo "staple app"
xcrun stapler staple "$OUTPUT"
xcrun stapler validate "$OUTPUT"

echo "package disk image"
scripts/dmg.sh "$OUTPUT" "$CANDIDATE_DMG" "$IDENTITY"

# The disk image is a separate Gatekeeper artifact and needs its own ticket.
echo "submit disk image for notarization"
xcrun notarytool submit "$CANDIDATE_DMG" \
    --keychain-profile otis-notary \
    --wait \
    --output-format json > "$DMG_NOTARY_RESULT"
cat "$DMG_NOTARY_RESULT"

DMG_STATUS=$(jq -er '.status' "$DMG_NOTARY_RESULT")
DMG_SUBMISSION_ID=$(jq -er '.id' "$DMG_NOTARY_RESULT")
xcrun notarytool log "$DMG_SUBMISSION_ID" \
    --keychain-profile otis-notary \
    "$DMG_NOTARY_LOG"
if [ "$DMG_STATUS" != "Accepted" ]; then
    echo "disk image notarization failed: $DMG_STATUS ($DMG_SUBMISSION_ID)" >&2
    exit 1
fi

xcrun stapler staple "$CANDIDATE_DMG"
xcrun stapler validate "$CANDIDATE_DMG"
(
    cd "$GENERATION"
    shasum -a 256 "$(basename "$CANDIDATE_DMG")" \
        > "$(basename "$CANDIDATE_CHECKSUM")"
)

echo "verify candidate artifact"
VERIFY_DIR=$(mktemp -d "${TMPDIR:-/tmp}/otis-release.XXXXXX")
MOUNT="$VERIFY_DIR/mnt"
trap 'hdiutil detach -quiet -force "$MOUNT" 2>/dev/null || true; rm -rf "$VERIFY_DIR"' EXIT
spctl --assess --type open --context context:primary-signature --verbose=3 \
    "$CANDIDATE_DMG"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$CANDIDATE_DMG"
MOUNTED="$MOUNT/Otis.app"
[ -L "$MOUNT/Applications" ]
xcrun stapler validate "$MOUNTED"
codesign --verify --deep --strict --verbose=2 "$MOUNTED"
MOUNTED_SPARKLE="$MOUNTED/Contents/Frameworks/Sparkle.framework"
[ -d "$MOUNTED_SPARKLE" ]
[ "$(readlink "$MOUNTED_SPARKLE/Sparkle")" = "Versions/Current/Sparkle" ]
[ "$(readlink "$MOUNTED_SPARKLE/Versions/Current")" = "B" ]
codesign --verify --strict --verbose=2 "$MOUNTED_SPARKLE"
spctl --assess --type exec --verbose=3 "$MOUNTED"
hdiutil detach -quiet "$MOUNT"
(
    cd "$GENERATION"
    shasum -a 256 -c "$(basename "$CANDIDATE_CHECKSUM")"
)

# Publish the verified generation last. The image moves first and the checksum
# is the completion marker, so a failed run cannot present mixed generations
# as a completed release.
rm -f "$CHECKSUM"
mv "$CANDIDATE_DMG" "$FINAL_DMG"
sed "s|$(basename "$CANDIDATE_DMG")|$(basename "$FINAL_DMG")|" \
    "$CANDIDATE_CHECKSUM" > "$CHECKSUM.tmp"
mv "$CHECKSUM.tmp" "$CHECKSUM"
if [ -d "$RELEASE_DIR" ]; then
    cp "$FINAL_DMG" "$RELEASE_DIR/"
    cp "$CHECKSUM" "$RELEASE_DIR/"
fi

NEXT_BUILD=$((BUILD + 1))
NEXT_METADATA=$(jq --argjson build "$NEXT_BUILD" '.build = $build' release.json)
printf '%s\n' "$NEXT_METADATA" > release.json

echo "released $FINAL_DMG"
cat "$CHECKSUM"
echo "notarization: app $SUBMISSION_ID, dmg $DMG_SUBMISSION_ID"
echo "next build: $NEXT_BUILD"

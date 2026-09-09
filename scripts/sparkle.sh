#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
VERSION=2.9.6
ARCHIVE="Sparkle-$VERSION.tar.xz"
CHECKSUM=52bf9e88cdd972fc0c81501377a880e90d47031bd8ca5462488f843e2609e192
URL="https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/$ARCHIVE"
CACHE="$ROOT/.build/sparkle-tools-$VERSION-$CHECKSUM"
TOOLS="$CACHE/bin"

fail() {
    echo "$*" >&2
    exit 1
}

configured() {
    jq -er "$1 | select(type == \"string\" and length > 0)" release.json
}

install_tools() {
    if [ -x "$TOOLS/generate_appcast" ] &&
        [ -x "$TOOLS/generate_keys" ] &&
        [ -d "$CACHE/Sparkle.framework" ] &&
        [ "$(cat "$CACHE/.archive-sha256" 2>/dev/null || true)" = \
            "$CHECKSUM" ]; then
        return
    fi


    command -v curl >/dev/null 2>&1 || fail "curl is required"
    command -v shasum >/dev/null 2>&1 || fail "shasum is required"
    work=$(mktemp -d "${TMPDIR:-/tmp}/otis-sparkle-tools.XXXXXX")
    trap 'rm -rf "$work"' EXIT HUP INT TERM
    echo "Downloading Sparkle $VERSION tools" >&2
    curl --fail --location --progress-bar "$URL" -o "$work/$ARCHIVE"
    actual=$(shasum -a 256 "$work/$ARCHIVE" | cut -d ' ' -f 1)
    [ "$actual" = "$CHECKSUM" ] || fail \
        "Sparkle archive checksum mismatch: expected $CHECKSUM, got $actual"
    mkdir -p "$work/extracted"
    tar -xJf "$work/$ARCHIVE" -C "$work/extracted"
    [ -x "$work/extracted/bin/generate_appcast" ] ||
        fail "Sparkle archive does not contain generate_appcast"
    [ -d "$work/extracted/Sparkle.framework" ] ||
        fail "Sparkle archive does not contain Sparkle.framework"
    rm -rf "$CACHE"
    mv "$work/extracted" "$CACHE"
    printf '%s\n' "$CHECKSUM" > "$CACHE/.archive-sha256"
    rm -rf "$work"
    trap - EXIT HUP INT TERM
}

public_key() {
    install_tools
    "$TOOLS/generate_keys" --account "$1" -p |
        tr -d '\r\n'
}

appcast() {
    [ "$#" -eq 2 ] || fail \
        "usage: scripts/sparkle.sh appcast DMG OUTPUT_XML"
    command -v jq >/dev/null 2>&1 || fail "jq is required"
    command -v hdiutil >/dev/null 2>&1 || fail "hdiutil is required"

    dmg_dir=$(dirname "$1")
    [ -d "$dmg_dir" ] || fail "missing disk image directory: $dmg_dir"
    dmg=$(cd "$dmg_dir" &&
        printf '%s/%s\n' "$(pwd -P)" "$(basename "$1")")
    [ -f "$dmg" ] || fail "missing disk image: $dmg"
    output_dir=$(dirname "$2")
    mkdir -p "$output_dir"
    output=$(cd "$output_dir" &&
        printf '%s/%s\n' "$(pwd -P)" "$(basename "$2")")

    expected_version=$(configured '.version')
    expected_key=$(configured '.sparkle.publicEDKey')
    account=$(configured '.sparkle.keychainAccount')
    key=$(public_key "$account")
    [ "$key" = "$expected_key" ] ||
        fail "Keychain public key does not match release.json"

    work=$(mktemp -d "${TMPDIR:-/tmp}/otis-appcast.XXXXXX")
    mount="$work/mount"
    mkdir -p "$mount" "$work/archive"
    trap 'hdiutil detach -quiet -force "$mount" 2>/dev/null || true; rm -rf "$work"' \
        EXIT HUP INT TERM
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$dmg"
    app="$mount/Otis.app"
    plist="$app/Contents/Info.plist"
    [ -f "$plist" ] || fail "disk image does not contain Otis.app"
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
        "$plist")
    build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
    bundled_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
    [ "$version" = "$expected_version" ] || fail \
        "disk image version $version does not match release.json $expected_version"
    [ "$bundled_key" = "$expected_key" ] || fail \
        "bundled Sparkle public key does not match release.json"
    case "$build" in
        ''|*[!0-9]*) fail "disk image has invalid build version: $build" ;;
    esac
    hdiutil detach -quiet "$mount"

    cp "$dmg" "$work/archive/$(basename "$dmg")"
    prefix="https://github.com/HeavyETL/otis-releases/releases/download/v$version/"
    "$TOOLS/generate_appcast" --account "$account" \
        --download-url-prefix "$prefix" --maximum-deltas 0 \
        --versions "$build" -o "$work/appcast.xml" "$work/archive"
    [ -s "$work/appcast.xml" ] || fail "generate_appcast produced no appcast"
    mv "$work/appcast.xml" "$output"
    rm -rf "$work"
    trap - EXIT HUP INT TERM
    echo "generated $output" >&2
}

case "${1:-}" in
    tools)
        [ "$#" -eq 1 ] || fail "usage: scripts/sparkle.sh tools"
        install_tools
        printf '%s\n' "$TOOLS"
        ;;
    appcast)
        shift
        appcast "$@"
        ;;
    *)
        fail "usage: scripts/sparkle.sh {tools|appcast DMG OUTPUT_XML}"
        ;;
esac

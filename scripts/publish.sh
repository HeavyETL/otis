#!/bin/sh
# Publish a verified release from otis-releases/ to HeavyETL/otis-releases.
set -e
NOTES_FILE=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --notes-file)
            if [ "$#" -lt 2 ]; then
                echo "error: --notes-file requires a path" >&2
                exit 1
            fi
            NOTES_FILE="$2"
            shift 2
            ;;
        *)
            echo "usage: $0 [--notes-file path]" >&2
            exit 1
            ;;
    esac
done
if [ -n "$NOTES_FILE" ] && [ -f "$NOTES_FILE" ]; then
    case "$NOTES_FILE" in
        /*) ;;
        *) NOTES_FILE="$PWD/$NOTES_FILE" ;;
    esac
else
    NOTES_FILE=""
fi
cd "$(dirname "$0")/.."
ROOT=$(pwd -P)
RELEASE_DIR="$ROOT/otis-releases"

VERSION=$(jq -er '.version | select(type == "string")' release.json)

# Credentials live in the gitignored .env at the repo root, or in the
# environment.
if [ -f "$ROOT/.env" ]; then
    # shellcheck disable=SC1091
    . "$ROOT/.env"
fi

CLIENT_ID="${HEAVYETL_CLIENT_ID:-$CLIENT_ID}"
KEY_PATH="${HEAVYETL_KEY_PATH:-$KEY_PATH}"
case "$KEY_PATH" in
    "~"*) KEY_PATH="$HOME${KEY_PATH#\~}" ;;
esac

if [ -z "$CLIENT_ID" ] || [ ! -f "$KEY_PATH" ]; then
    echo "error: set HEAVYETL_CLIENT_ID and HEAVYETL_KEY_PATH in .env" >&2
    exit 1
fi

[ -d "$RELEASE_DIR" ] || {
    echo "error: $RELEASE_DIR not found" >&2
    exit 1
}
cd "$RELEASE_DIR"

TAG="v$VERSION"
DMG="Otis-$VERSION-macos-arm64.dmg"
CHECKSUM="$DMG.sha256"
APPCAST="$RELEASE_DIR/appcast.xml"
# Stable asset name so /releases/latest/download/ always resolves.
LATEST_DMG="Otis-macos-arm64-latest.dmg"

if [ ! -f "$DMG" ]; then
    echo "error: artifact $DMG not found" >&2
    exit 1
fi

if [ ! -f "$CHECKSUM" ]; then
    echo "generating checksum for $DMG..."
    shasum -a 256 "$DMG" > "$CHECKSUM"
fi

echo "verifying $DMG checksum..."
shasum -a 256 -c "$CHECKSUM"
cp -f "$DMG" "$LATEST_DMG"

echo "generating appcast for $DMG..."
"$ROOT/scripts/sparkle.sh" appcast "$RELEASE_DIR/$DMG" "$APPCAST"

echo "minting GitHub App token..."
b64url() { openssl base64 | tr -d '=' | tr '/+' '_-' | tr -d '\n'; }
NOW=$(date +%s)
HEADER=$(printf '%s' '{"typ":"JWT","alg":"RS256"}' | b64url)
PAYLOAD=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' \
    "$((NOW - 60))" "$((NOW + 600))" "$CLIENT_ID" | b64url)
SIGNATURE=$(printf '%s' "${HEADER}.${PAYLOAD}" |
    openssl dgst -sha256 -sign "$KEY_PATH" | b64url)
JWT="${HEADER}.${PAYLOAD}.${SIGNATURE}"

INSTALLATIONS=$(curl -sS -H "Authorization: Bearer $JWT" \
    -H "Accept: application/vnd.github+json" \
    https://api.github.com/app/installations)
INSTALLATION_ID=$(printf '%s' "$INSTALLATIONS" | jq -er '
    if type == "array" then
        map(select(.account.login == "HeavyETL"))[0].id
    else
        error(.message // "GitHub App installation lookup failed")
    end
')

TOKEN_RESPONSE=$(curl -sS -X POST \
    -H "Authorization: Bearer $JWT" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/app/installations/$INSTALLATION_ID/access_tokens")
TOKEN=$(printf '%s' "$TOKEN_RESPONSE" | jq -er '
    if .token then .token
    else error(.message // "GitHub App token request failed") end
')

export GH_TOKEN="$TOKEN"

echo "creating draft $TAG in HeavyETL/otis-releases as GitHub App..."
if gh release view "$TAG" --repo HeavyETL/otis-releases >/dev/null 2>&1; then
    echo "error: release tag $TAG already exists" >&2
    exit 1
fi

set --
if [ -n "$NOTES_FILE" ]; then
    set -- --notes-file "$NOTES_FILE"
fi

gh release create "$TAG" \
    --repo HeavyETL/otis-releases \
    --title "Otis $VERSION" \
    "$@" \
    --draft \
    "$DMG" "$CHECKSUM" "$APPCAST" "$LATEST_DMG"

echo "publishing $TAG..."
gh release edit "$TAG" \
    --repo HeavyETL/otis-releases \
    --draft=false

echo "published $TAG successfully"

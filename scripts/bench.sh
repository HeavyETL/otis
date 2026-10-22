#!/bin/sh
# ASR benchmark: build runner -> fetch clips/models -> run otis-bench -> score [-> chart].
# Writes bench/results/YYYY-MM-DD-<models>-<sets>.md (+ .json, + .png with --chart).
# See bench/README.md.
#
#   scripts/bench.sh [--models all|catalog|candidates|a,b] [--sets librispeech,ami,long,local]
#                    [--local DIR] [--chart]
set -e

MODELS=all
SETS=librispeech,ami
LOCAL=
CHART=false
while [ $# -gt 0 ]; do
    case "$1" in
        --models) MODELS=$2; shift 2 ;;
        --sets) SETS=$2; shift 2 ;;
        --local) LOCAL=$2; shift 2 ;;
        --chart) CHART=true; shift ;;
        -h|--help) sed -n 2,7p "$0"; exit 0 ;;
        *) echo "bench: unknown argument $1" >&2; exit 64 ;;
    esac
done
for TOOL in uv jq xcodebuild; do
    command -v "$TOOL" >/dev/null || { echo "bench: $TOOL not found" >&2; exit 1; }
done

cd "$(dirname "$0")/.."
ROOT=$(pwd)
CACHE=$ROOT/bench/.cache
if [ -n "$LOCAL" ]; then
    LOCAL=$(cd "$LOCAL" && pwd)
    case ",$SETS," in *,local,*) ;; *) SETS=$SETS,local ;; esac
fi

# Resolve groups (all = Otis catalog from Registry.swift + Bark candidates).
IDS=$(uv run --quiet bench/fetch.py --list --models "$MODELS")

echo "== build otis-bench, bark-unpack"
# Same transitive pins as the app; a fresh resolve does not compile.
# Built before fetch: fetch.py needs bark-unpack for catalog models that
# declare an unpack step (ModelArtifact.unpack).
cp Package.resolved bench/runner/Package.resolved
LOG=$CACHE/runner-build.log
mkdir -p "$CACHE"
: > "$LOG"
for SCHEME in otis-bench bark-unpack; do
    if ! (cd bench/runner && xcodebuild -scheme "$SCHEME" -configuration Release \
        -destination 'platform=macOS,arch=arm64' \
        -derivedDataPath "$CACHE/runner-xcode" \
        -skipPackagePluginValidation -skipMacroValidation \
        -quiet build) >> "$LOG" 2>&1; then
        echo "bench: xcodebuild $SCHEME failed:" >&2
        tail -20 "$LOG" >&2
        exit 1
    fi
done
BIN=$CACHE/runner-xcode/Build/Products/Release/otis-bench
UNPACK=$CACHE/runner-xcode/Build/Products/Release/bark-unpack

echo "== fetch"
set -- --models "$MODELS" --sets "$SETS" --bark-unpack "$UNPACK"
[ -n "$LOCAL" ] && set -- "$@" --local "$LOCAL"
uv run --quiet bench/fetch.py "$@"

DATE=$(date +%Y-%m-%d)
TAG=$DATE-$(echo "$MODELS" | tr , _)-$(echo "$SETS" | tr , _)
RUNS=$CACHE/runs/$TAG
mkdir -p "$RUNS" bench/results
MANIFEST=$CACHE/data/manifest.json

SCORE_ARGS=
PADS=
for M in $IDS; do
    META=$CACHE/models/$M/.bench.json
    ENGINE=$(jq -er .engine "$META")
    PAD=$(jq -er .pad "$META")
    TOK=$(jq -r '.tokenizer_cache // empty' "$META")
    PADS="$PADS $M=$PAD"
    echo "== run $M ($ENGINE, pad $PAD s)"
    # One process per model, sequential, so memory figures are per model.
    # A failing model is reported by score.py, not fatal for the others.
    DIR=$(jq -er .model_dir "$META")
    if ! "$BIN" "$ENGINE" "$DIR" "$MANIFEST" "$PAD" "$RUNS/$M.jsonl" \
        $TOK 2>"$RUNS/$M.log"; then
        echo "bench: $M failed, see $RUNS/$M.log" >&2
    fi
    SCORE_ARGS="$SCORE_ARGS $M=$RUNS/$M.jsonl"
done

echo "== score"
BASE=$(echo "$IDS" | head -n 1)
OUT=bench/results/$TAG.md
CHIP=$(sysctl -n machdep.cpu.brand_string)
MEM=$(( $(sysctl -n hw.memsize) / 1073741824 ))
{
    echo "# ASR benchmark $DATE"
    echo
    echo "- Command: \`scripts/bench.sh --models $MODELS --sets $SETS\`"
    echo "- Machine: $CHIP, ${MEM} GB, macOS $(sw_vers -productVersion)"
    echo "- Otis revision: $(jj log -r @- --no-graph -T 'commit_id.short()' 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo unknown)"
    echo "- Runner: bench/runner (mlx-audio-swift 0.1.3, otis Package.resolved), loads as MLXTranscriber.warmUp, bf16 compute, default generate params"
    echo "- Pads (leading silence s):$PADS"
    echo "- Baseline for Δ: $BASE"
    echo
    # shellcheck disable=SC2086
    uv run --quiet bench/score.py --manifest "$MANIFEST" --baseline "$BASE" \
        --models-dir "$CACHE/models" --json "bench/results/$TAG.json" $SCORE_ARGS
    if [ "$CHART" = true ]; then
        echo
        echo "![WER vs size]($TAG.png)"
    fi
} > "$OUT"
if [ "$CHART" = true ]; then
    echo "== chart"
    uv run --quiet bench/chart.py "bench/results/$TAG.json" "bench/results/$TAG.png"
fi
cat "$OUT"
echo "wrote $OUT"

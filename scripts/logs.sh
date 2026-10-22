#!/usr/bin/env bash
# Stream or show Otis unified log entries.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: scripts/logs.sh [--prod] [--last DURATION]

  (default)        stream live entries, including debug, from staging
  --last DURATION  show stored entries from the last DURATION (e.g. 10m, 1h)
  --prod           read production (dev.szup.otis) instead of staging
  -h, --help       show this help
EOF
}

subsystem="dev.szup.otis.staging"
last=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prod) subsystem="dev.szup.otis"; shift ;;
    --last)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      last="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

predicate="subsystem == \"$subsystem\""

if [[ -n "$last" ]]; then
  exec log show --last "$last" --info --debug --style compact \
    --predicate "$predicate"
fi
exec log stream --level debug --style compact --predicate "$predicate"

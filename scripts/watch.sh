#!/bin/sh
# Run the newest debug or staging build and restart when either is replaced.
cd "$(dirname "$0")/.." || exit 1

STAGING="$HOME/Applications/Otis Staging.app/Contents/MacOS/otis"
DEBUG=.build/debug/otis
pid=

inode() { stat -f %i "$1" 2>/dev/null; }

pick() {
    if [ -f "$DEBUG" ] && [ -f "$STAGING" ]; then
        [ "$DEBUG" -nt "$STAGING" ] && echo "$DEBUG" || echo "$STAGING"
    elif [ -f "$DEBUG" ]; then
        echo "$DEBUG"
    elif [ -f "$STAGING" ]; then
        echo "$STAGING"
    else
        echo "no binary found" >&2
        exit 1
    fi
}

stop_app() {
    [ -n "$pid" ] || return
    kill -TERM "$pid" 2>/dev/null || true
    while kill -0 "$pid" 2>/dev/null; do
        sleep 0.1
    done
    wait "$pid" 2>/dev/null || true
    pid=
}

shutdown() {
    trap - INT TERM HUP EXIT
    stop_app
    exit
}

trap shutdown INT TERM HUP EXIT
BIN=$(pick)

while :; do
    si=$(inode "$STAGING")
    di=$(inode "$DEBUG")
    if [ "$BIN" = "$DEBUG" ]; then
        channel=debug
    else
        channel=staging
    fi
    echo "● $channel"
    "$BIN" "$@" &
    pid=$!

    while kill -0 "$pid" 2>/dev/null; do
        sleep 1
        new_si=$(inode "$STAGING")
        new_di=$(inode "$DEBUG")
        changed=
        [ -n "$new_di" ] && [ "$new_di" != "$di" ] &&
            changed="$DEBUG"
        [ -n "$new_si" ] && [ "$new_si" != "$si" ] &&
            changed="$STAGING"
        [ -n "$changed" ] || continue

        BIN=$(pick)
        if [ "$BIN" = "$DEBUG" ]; then
            channel=debug
        else
            channel=staging
        fi
        echo "↻ build updated, restarting $channel"
        stop_app
        break
    done

    if [ -n "$pid" ]; then
        wait "$pid" 2>/dev/null || true
        pid=
        exit
    fi
done

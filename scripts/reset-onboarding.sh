#!/bin/sh
# Put the staging app back into the fresh-user state so onboarding can be
# exercised end to end: TCC grants reset, onboarding markers cleared, app
# relaunched from its bundle.
#
#   scripts/reset-onboarding.sh            # reset and relaunch
#   scripts/reset-onboarding.sh --no-launch
#   scripts/reset-onboarding.sh --all      # also wipe every Otis default
#   scripts/reset-onboarding.sh --prod     # target dev.szup.otis instead
set -e

BUNDLE_ID=dev.szup.otis.staging
APP="$HOME/Applications/Otis Staging.app"
LAUNCH=true
ALL=false
for arg in "$@"; do
    case "$arg" in
        --no-launch) LAUNCH=false ;;
        --all) ALL=true ;;
        --prod)
            BUNDLE_ID=dev.szup.otis
            APP="/Applications/Otis.app"
            ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

echo "quit $BUNDLE_ID"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" 2>/dev/null || true
sleep 1

echo "reset TCC"
tccutil reset Accessibility "$BUNDLE_ID"
tccutil reset Microphone "$BUNDLE_ID"

if $ALL; then
    echo "delete all defaults"
    defaults delete "$BUNDLE_ID" 2>/dev/null || true
else
    echo "delete onboarding defaults"
    for key in onboardingCompleted onboardingSigningRequirement; do
        defaults delete "$BUNDLE_ID" "$key" 2>/dev/null || true
    done
fi

if $LAUNCH; then
    if [ ! -d "$APP" ]; then
        echo "$APP not found; run scripts/build.sh first" >&2
        exit 1
    fi
    echo "launch $APP"
    open "$APP"
fi

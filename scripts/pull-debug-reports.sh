#!/bin/bash
# Copies Shake to Debug reports from a connected iPhone (default) or the booted simulator.
#   scripts/pull-debug-reports.sh             # first connected physical iPhone
#   DEVICE=<udid|name> scripts/pull-debug-reports.sh
#   scripts/pull-debug-reports.sh --simulator # booted simulator
set -euo pipefail

readonly BUNDLE_ID="${BUNDLE_ID:-org.philipcook.Podcasts}"
readonly FOLDER="Debug Reports"
readonly DEST="${DEST:-$HOME/Downloads/Podcasts Debug Reports}"

fail() { echo "Error: $*" >&2; exit 1; }
mkdir -p "$DEST"

if [[ "${1:-}" == "--simulator" ]]; then
    container=$(xcrun simctl get_app_container booted "$BUNDLE_ID" data 2>/dev/null) \
        || fail "No booted simulator has $BUNDLE_ID installed."
    [[ -d "$container/Documents/$FOLDER" ]] || fail "No debug reports saved on the simulator yet."
    cp -R "$container/Documents/$FOLDER/." "$DEST/"
else
    if [[ -z "${DEVICE:-}" ]]; then
        DEVICE=$(xcrun devicectl list devices 2>/dev/null | awk '/connected/ && /physical/ && /iPhone/ {
            for (i = 1; i <= NF; i++) if ($i == "(UDID)") { print $(i - 1); exit } }')
        [[ -n "$DEVICE" ]] || fail "No connected iPhone found. Connect and unlock it, or set DEVICE."
    fi
    xcrun devicectl device copy from --device "$DEVICE" --domain-type appDataContainer \
        --domain-identifier "$BUNDLE_ID" --source "Documents/$FOLDER" --destination "$DEST" >/dev/null \
        || fail "Could not copy reports from $DEVICE. Use Finder › iPhone › Files instead."
fi

echo "Debug reports in $DEST:"
ls -1t "$DEST" | head -10

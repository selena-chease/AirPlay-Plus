#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
sources=()
for source in "$ROOT"/Sources/*.swift; do
    [[ "$(basename "$source")" == "AirPlayPlusApp.swift" ]] && continue
    sources+=("$source")
done
swiftc -Onone -parse-as-library -swift-version 6 \
    -target "$(uname -m)-apple-macosx15.0" \
    "${sources[@]}" "$ROOT/Tests/CoreRegressionTests.swift" \
    -o "$STAGE/core-regressions"

# The groups are independent, so run them side by side.
pids=()
for group in ${@:-core formats workflow player resume reconnect failures instant subtitles-prepared subtitles-instant}; do
    mkdir "$STAGE/$group"
    "$STAGE/core-regressions" "$STAGE/$group" "$group" &
    pids+=($!)
done
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit "$status"

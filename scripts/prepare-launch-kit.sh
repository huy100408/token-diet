#!/bin/bash
# Checks the launch copy and renders the 1270x760 screenshots offscreen. Opens no window.
# Uses the sample requests in scripts/samples against a local mock: no real API, config or rc file.
set -euo pipefail
cd "$(dirname "$0")/.."

python3 scripts/check-launch-copy.py launch-kit/launch-copy.md

SCRATCH=${SCRATCH_PATH:-.build}
nice swift build -c release --scratch-path "$SCRATCH" --product TokenDiet
BIN=$(swift build -c release --scratch-path "$SCRATCH" --show-bin-path)

WORK=$(mktemp -d)
MOCK_PID=
cleanup() {
    [[ -z "$MOCK_PID" ]] || kill "$MOCK_PID" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

swiftc -o "$WORK/mock" scripts/mock-upstream.swift
"$WORK/mock" > "$WORK/port" &
MOCK_PID=$!
disown # no "Terminated" notice when cleanup kills it
for _ in {1..50}; do [[ -s "$WORK/port" ]] && break; sleep 0.1; done
[[ -s "$WORK/port" ]] || { echo "Mock upstream did not start" >&2; exit 1; }

# alarm: a hung render must not leave a background app behind.
TOKEN_DIET_HOME="$WORK/home" MOCK_UPSTREAM="http://127.0.0.1:$(cat "$WORK/port")" \
    perl -e 'alarm 120; exec @ARGV' "$BIN/TokenDiet" --render-launch-kit "$WORK/shots"

shopt -s nullglob
shots=("$WORK"/shots/*.png)
(( ${#shots[@]} > 0 )) || { echo "The app rendered no PNGs" >&2; exit 1; }
for shot in "${shots[@]}"; do
    sips -z 760 1270 "$shot" --out "launch-kit/$(basename "$shot")" >/dev/null
done
echo "Wrote ${#shots[@]} screenshots to launch-kit/"

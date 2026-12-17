#!/usr/bin/env bash
set -euo pipefail

# Verifies that a Release binary contains zero development audio-capture strings or symbols
# (PRD decision D1/D2: capture code is compiled out completely outside DEBUG builds).
#
# Usage: ./scripts/verify_no_dev_capture.sh <binary_path> [<binary_path> ...]

if [[ "$#" -lt 1 ]]; then
    echo "usage: $0 <binary_path> [<binary_path> ...]" >&2
    exit 2
fi

PATTERN='dev-capture|DevAudioCapture|\.dev-capture-managed|voice\.input\.dev-capture'

for bin in "$@"; do
    if [[ ! -f "$bin" ]]; then
        echo "error: binary not found: $bin" >&2
        exit 2
    fi
    hits="$(strings -a "$bin" | grep -E "$PATTERN" || true)"
    if [[ -n "$hits" ]]; then
        echo "FAIL: forbidden dev-capture marker found in Release binary: $bin" >&2
        printf '%s\n' "$hits" >&2
        exit 1
    fi
    echo "OK: 0 dev-capture matches in $bin"
done

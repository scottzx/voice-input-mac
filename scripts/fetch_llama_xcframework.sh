#!/usr/bin/env bash
# Fetch the pinned official llama.cpp Apple XCFramework (macOS arm64/x86_64 + iOS arm64).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LLAMA_TAG="${LLAMA_XCFRAMEWORK_TAG:-b13032}"
EXPECTED_SHA256="${LLAMA_XCFRAMEWORK_SHA256:-c42a9588bbcd2565f95d0f5c5c832f327396ffe40baa75e3316047d895bbb942}"
URL="https://github.com/ggml-org/llama.cpp/releases/download/${LLAMA_TAG}/llama-${LLAMA_TAG}-xcframework.zip"
DEST="${1:-$ROOT/Vendor/llama.xcframework}"

if [[ -d "$DEST/macos-arm64_x86_64/llama.framework" && -d "$DEST/ios-arm64/llama.framework" ]]; then
    echo "llama.xcframework already present at $DEST"
    exit 0
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/llama-xcframework.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

ZIP="$TMP_DIR/llama-${LLAMA_TAG}-xcframework.zip"
echo "Downloading $URL ..."
curl -fL --progress-bar -o "$ZIP" "$URL"

ACTUAL_SHA256="$(shasum -a 256 "$ZIP" | awk '{print $1}')"
if [[ -n "$EXPECTED_SHA256" && "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
    echo "error: SHA256 mismatch for $ZIP" >&2
    echo "  expected: $EXPECTED_SHA256" >&2
    echo "  actual:   $ACTUAL_SHA256" >&2
    exit 1
fi

unzip -q "$ZIP" -d "$TMP_DIR/unpacked"
SRC="$TMP_DIR/unpacked/build-apple/llama.xcframework"
if [[ ! -d "$SRC" ]]; then
    echo "error: llama.xcframework not found inside archive" >&2
    exit 1
fi

mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
mv "$SRC" "$DEST"
echo "Installed $DEST ($LLAMA_TAG)"

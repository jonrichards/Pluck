#!/bin/bash
set -euo pipefail

SPARKLE_VERSION="2.11.0"
SPARKLE_SHA256="34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e"
SPARKLE_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="${REPO_ROOT}/vendor/Sparkle"
MARKER_FILE="${VENDOR_DIR}/.sparkle-version"

if [ -f "$MARKER_FILE" ] && [ "$(cat "$MARKER_FILE")" = "$SPARKLE_VERSION" ] && [ -d "${VENDOR_DIR}/Sparkle.framework" ]; then
    exit 0
fi

echo "Fetching Sparkle ${SPARKLE_VERSION}..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ARCHIVE="${TMP_DIR}/Sparkle-${SPARKLE_VERSION}.tar.xz"
curl -fSL "$SPARKLE_URL" -o "$ARCHIVE"

ACTUAL_SHA256="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
if [ "$ACTUAL_SHA256" != "$SPARKLE_SHA256" ]; then
    echo "Error: Sparkle checksum mismatch!" >&2
    echo "  Expected: $SPARKLE_SHA256" >&2
    echo "  Actual:   $ACTUAL_SHA256" >&2
    exit 1
fi

rm -rf "$VENDOR_DIR"
mkdir -p "$VENDOR_DIR"
tar -xf "$ARCHIVE" -C "$VENDOR_DIR" ./Sparkle.framework ./bin ./LICENSE
printf '%s\n' "$SPARKLE_VERSION" > "$MARKER_FILE"
echo "Sparkle ${SPARKLE_VERSION} ready in vendor/Sparkle."

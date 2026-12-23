#!/bin/bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 <path/to/Pluck.app> <signing-identity> [--runtime]" >&2
    exit 1
fi

APP_PATH="$1"
SIGN_IDENTITY="$2"
RUNTIME_MODE="${3:-}"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENTITLEMENTS="${REPO_ROOT}/Pluck/Pluck.entitlements"

SIGN_FLAGS=(--force)
if [ "$RUNTIME_MODE" = "--runtime" ]; then
    SIGN_FLAGS+=(--options runtime --timestamp)
fi

SPARKLE_FW="${APP_PATH}/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE_FW" ]; then
    SPARKLE_B="${SPARKLE_FW}/Versions/B"
    # Sign Sparkle nested components inside-out for Hardened Runtime & notarization
    for COMPONENT in \
        "${SPARKLE_B}/XPCServices/Installer.xpc" \
        "${SPARKLE_B}/XPCServices/Downloader.xpc" \
        "${SPARKLE_B}/Autoupdate" \
        "${SPARKLE_B}/Updater.app" \
        "${SPARKLE_FW}"; do
        if [ -e "$COMPONENT" ]; then
            codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" "$COMPONENT"
        fi
    done
fi

codesign "${SIGN_FLAGS[@]}" --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_PATH"

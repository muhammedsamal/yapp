#!/usr/bin/env bash
set -euo pipefail

REPO="muhammedsamal/yapp"
APP_NAME="Yapp.app"
INSTALL_DIR="/Applications"
FALLBACK_URL="https://github.com/${REPO}/releases/download/v0.2.0/Yapp-v0.2.0-arm64.zip"

if [ "$(uname -s)" != "Darwin" ]; then
    echo "Error: Yapp requires macOS." >&2
    exit 1
fi

if [ "$(uname -m)" != "arm64" ]; then
    echo "Error: Prebuilt Yapp releases currently target Apple Silicon (arm64). Build from source on Intel Macs." >&2
    exit 1
fi

echo "==> Finding latest Yapp release..."
ZIP_URL="$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
    | sed -n 's/.*"browser_download_url":[[:space:]]*"\([^"]*arm64\.zip\)".*/\1/p' \
    | head -n 1 || true)"

if [ -z "$ZIP_URL" ]; then
    ZIP_URL="$FALLBACK_URL"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

echo "==> Downloading $(basename "$ZIP_URL")..."
curl -fL --progress-bar "$ZIP_URL" -o "$TMP_DIR/Yapp.zip"

echo "==> Extracting ${APP_NAME}..."
ditto -x -k "$TMP_DIR/Yapp.zip" "$TMP_DIR"

if [ ! -d "$TMP_DIR/$APP_NAME" ]; then
    echo "Error: ${APP_NAME} not found inside archive." >&2
    exit 1
fi

# Quit existing instance cleanly before swapping
pkill -x Yapp 2>/dev/null || true
sleep 0.3

echo "==> Installing to ${INSTALL_DIR}/${APP_NAME}..."
if [ -w "$INSTALL_DIR" ]; then
    rm -rf "${INSTALL_DIR}/${APP_NAME}"
    ditto "$TMP_DIR/$APP_NAME" "${INSTALL_DIR}/${APP_NAME}"
    xattr -cr "${INSTALL_DIR}/${APP_NAME}" 2>/dev/null || true
else
    sudo rm -rf "${INSTALL_DIR}/${APP_NAME}"
    sudo ditto "$TMP_DIR/$APP_NAME" "${INSTALL_DIR}/${APP_NAME}"
    sudo xattr -cr "${INSTALL_DIR}/${APP_NAME}" 2>/dev/null || true
fi

echo "==> Launching Yapp..."
open "${INSTALL_DIR}/${APP_NAME}"
echo "Done! Press ⌘ Space to open Yapp."

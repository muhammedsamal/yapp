#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/build/Yapp.app"

echo "==> [1/3] Building Rust core (release)..."
cargo build --release --manifest-path "$ROOT_DIR/core/Cargo.toml"

echo "==> [2/3] Building SwiftUI + AppKit app (release)..."
swift build --disable-sandbox -c release --package-path "$ROOT_DIR"

BIN_PATH="$(swift build --disable-sandbox -c release --package-path "$ROOT_DIR" --show-bin-path)/Yapp"

echo "==> [3/3] Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/Yapp"
if [ -f "$ROOT_DIR/app/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/app/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Yapp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>dev.yapp.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Yapp</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Yapp uses the microphone for real-time voice dictation.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>Yapp reads your upcoming calendar events to show your next meeting at the top of the launcher.</string>
    <key>NSCalendarsUsageDescription</key>
    <string>Yapp reads your upcoming calendar events to show your next meeting at the top of the launcher.</string>
</dict>
</plist>
EOF

SIGN_ID="${SIGN_IDENTITY:--}"
if [ "$SIGN_ID" = "-" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Yapp Dev"'; then
        SIGN_ID="Yapp Dev"
    # Pre-rename certificate: existing macOS permission grants are tied to it.
    elif security find-identity -v -p codesigning 2>/dev/null | grep -q '"Mycast Dev"'; then
        SIGN_ID="Mycast Dev"
    elif APPLE_ID="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -n 1)" && [ -n "$APPLE_ID" ]; then
        SIGN_ID="$APPLE_ID"
    fi
fi

echo "==> Signing with identity: $SIGN_ID"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE" 2>/dev/null || true

echo "==> Built: $APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/Yapp"

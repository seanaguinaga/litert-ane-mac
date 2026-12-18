#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

echo "Building LiteRTANE (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/LiteRTANE"
APP_DIR="$SCRIPT_DIR/LiteRTANE.app"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/bin"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/LiteRTANE"

# Bundle standalone arm64 uv binary so the .app has zero external dependencies
UV_DEST="$APP_DIR/Contents/Resources/bin/uv"
if command -v uv >/dev/null 2>&1 && file "$(command -v uv)" | grep -q "arm64"; then
    echo "Bundling local arm64 uv from $(command -v uv)..."
    cp "$(command -v uv)" "$UV_DEST"
else
    echo "Downloading standalone arm64 uv to bundle inside app..."
    TMP_UV="$(mktemp -d)"
    curl -fsSL "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz" | tar -xz -C "$TMP_UV"
    cp "$TMP_UV/uv-aarch64-apple-darwin/uv" "$UV_DEST"
    rm -rf "$TMP_UV"
fi
chmod +x "$UV_DEST"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>LiteRTANE</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.litert-ane</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>LiteRT ANE</string>
    <key>CFBundleDisplayName</key>
    <string>LiteRT ANE</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "Built $APP_DIR"

#!/bin/zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SnapNote"
BUNDLE_ID="com.chenzhao.SnapNote"
BUILD_DIR="$PROJECT_DIR/.build/release"
DIST_APP="$PROJECT_DIR/dist/${APP_NAME}.app"
INSTALL_APP="/Applications/${APP_NAME}.app"

echo "==> 1. Building release binary..."
cd "$PROJECT_DIR"
swift build -c release

echo "==> 2. Generating AppIcon.icns..."
ICONSET_DIR="$PROJECT_DIR/.build/AppIcon.iconset"
ICNS_FILE="$PROJECT_DIR/.build/AppIcon.icns"
rm -rf "$ICONSET_DIR" "$ICNS_FILE"
swift "$PROJECT_DIR/scripts/generate-icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$ICNS_FILE"

echo "==> 3. Assembling ${APP_NAME}.app bundle..."
rm -rf "$DIST_APP"
mkdir -p "$DIST_APP/Contents/MacOS" "$DIST_APP/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$DIST_APP/Contents/MacOS/$APP_NAME"
chmod +x "$DIST_APP/Contents/MacOS/$APP_NAME"
cp "$ICNS_FILE" "$DIST_APP/Contents/Resources/AppIcon.icns"

cat > "$DIST_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> 4. Signing bundle (ad-hoc local signature)..."
codesign --force --deep --sign - "$DIST_APP"

if [[ "${1:-}" == "--install" ]]; then
    echo "==> 5. Installing to ${INSTALL_APP}..."
    pkill -x "$APP_NAME" 2>/dev/null || true
    sleep 0.3
    rm -rf "$INSTALL_APP"
    cp -R "$DIST_APP" "$INSTALL_APP"
    echo "==> Installed successfully: ${INSTALL_APP}"
else
    echo "==> Built bundle: ${DIST_APP} (pass --install to install to /Applications)"
fi

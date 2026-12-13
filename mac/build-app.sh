#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$SCRIPT_DIR"

VERSION="1.6.3"
APP_NAME="DeskBridge"
APP_DIR="$SCRIPT_DIR/dist/${APP_NAME}.app"
DMG_STAGING="$SCRIPT_DIR/dist/dmg_staging"
DMG_OUT="$SCRIPT_DIR/dist/${APP_NAME}-${VERSION}-arm64.dmg"

if [[ ! -f "$SCRIPT_DIR/Resources/AppIcon.icns" ]]; then
  echo "==> Generating AppIcon.icns..."
  swift "$ROOT_DIR/assets/generate_icons.swift" "$ROOT_DIR"
  mkdir -p "$SCRIPT_DIR/Resources"
  iconutil -c icns "$ROOT_DIR/assets/AppIcon.iconset" -o "$SCRIPT_DIR/Resources/AppIcon.icns"
fi

echo "==> Building ${APP_NAME} (Release, arm64)..."
swift build -c release "$@"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp ".build/release/${APP_NAME}" "$APP_DIR/Contents/MacOS/${APP_NAME}"
chmod +x "$APP_DIR/Contents/MacOS/${APP_NAME}"
cp "$SCRIPT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>com.deskbridge.macos</string>
    <key>CFBundleVersion</key>
    <string>163</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "==> Ad-hoc signing ${APP_NAME}.app..."
codesign --force --deep --sign - "$APP_DIR"

echo "==> Packaging DMG installer: ${DMG_OUT}..."
rm -rf "$DMG_STAGING" "$DMG_OUT"
mkdir -p "$DMG_STAGING"
cp -R "$APP_DIR" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

# No disk-device attachment required, including on headless build hosts.
RAW="$SCRIPT_DIR/dist/DeskBridge-staging.dmg"
hdiutil makehybrid -ov -hfs -hfs-volume-name "$APP_NAME $VERSION" -o "$RAW" "$DMG_STAGING"
hdiutil convert "$RAW" -format UDZO -o "$DMG_OUT"
hdiutil verify "$DMG_OUT"
codesign --verify --strict --deep "$APP_DIR"
rm -f "$RAW"
rm -rf "$DMG_STAGING"
echo "==> Done!"
echo "    App: $APP_DIR"
echo "    DMG: $DMG_OUT"

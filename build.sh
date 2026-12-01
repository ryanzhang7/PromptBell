#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="PromptBell"
VERSION="${PROMPTBELL_VERSION:-0.3.0}"
BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/${APP_NAME}.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

MAKE_DMG=0
MAKE_ZIP=0
for arg in "$@"; do
  case "$arg" in
    --dmg) MAKE_DMG=1 ;;
    --zip) MAKE_ZIP=1 ;;
  esac
done

echo "==> Building PromptBell v${VERSION} release binaries..."
cd "$ROOT_DIR"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
echo "==> Binary directory: $BIN_DIR"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_DIR/PromptBell" "$MACOS_DIR/PromptBell"
cp "$BIN_DIR/promptbell-runner" "$MACOS_DIR/promptbell-runner"
chmod +x "$MACOS_DIR/PromptBell" "$MACOS_DIR/promptbell-runner"

echo "==> Generating native macOS AppIcon.icns..."
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

cat > "$CONTENTS_DIR/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>PromptBell</string>
    <key>CFBundleExecutable</key>
    <string>PromptBell</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>io.promptbell.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>PromptBell</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>3</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

/usr/bin/plutil -lint "$CONTENTS_DIR/Info.plist"

echo "==> Applying local ad-hoc code signature..."
/usr/bin/codesign --force --sign - --identifier io.promptbell.runner "$MACOS_DIR/promptbell-runner"
/usr/bin/codesign --force --deep --sign - "$APP_DIR"

echo "==> App bundle ready: $APP_DIR"

if (( MAKE_ZIP == 1 )); then
  ZIP_PATH="$BUILD_DIR/${APP_NAME}-${VERSION}-macOS.zip"
  rm -f "$ZIP_PATH"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$ZIP_PATH"
  echo "==> ZIP created: $ZIP_PATH"
fi

if (( MAKE_DMG == 1 )); then
  DMG_PATH="$BUILD_DIR/${APP_NAME}-${VERSION}-macOS.dmg"
  DMG_STAGE="$BUILD_DIR/dmg-stage"
  rm -rf "$DMG_STAGE" "$DMG_PATH"
  mkdir -p "$DMG_STAGE"
  cp -R "$APP_DIR" "$DMG_STAGE/"
  ln -s /Applications "$DMG_STAGE/Applications"
  /usr/bin/hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
  rm -rf "$DMG_STAGE"
  echo "==> DMG created: $DMG_PATH"
fi

echo "==> Done."
echo "    Run:     open \"$APP_DIR\""
echo "    Install: cp -R \"$APP_DIR\" /Applications/"

#!/bin/bash
# Builds the USB Backup app into a double-clickable .app bundle and zips it.
# Usage: bash scripts/make-app.sh [arm64|x86_64]
set -euo pipefail

ARCH="${1:-$(uname -m)}"
DISPLAY_NAME="USB Backup"
EXECUTABLE="USBBackup"
VERSION="0.14.0"
BUILD_NUMBER="${GITHUB_RUN_NUMBER:-1}"

echo "== Building $EXECUTABLE on $(uname -m) =="
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
EXEC_PATH="$BIN_DIR/$EXECUTABLE"
if [ ! -f "$EXEC_PATH" ]; then
  echo "ERROR: the built program was not found at $EXEC_PATH"
  exit 1
fi

OUT_DIR="build"
APP_DIR="$OUT_DIR/$DISPLAY_NAME.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"

cp "$EXEC_PATH" "$APP_DIR/Contents/MacOS/$EXECUTABLE"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE}</string>
    <key>CFBundleIdentifier</key>
    <string>ca.cmes.usbbackup</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${DISPLAY_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "== Signing (ad hoc) =="
/usr/bin/codesign --force --deep --sign - "$APP_DIR"

echo "== Zipping =="
mkdir -p "$OUT_DIR"
ZIP="$OUT_DIR/USBBackup-${ARCH}.zip"
rm -f "$ZIP"
/usr/bin/ditto -c -k --keepParent "$APP_DIR" "$ZIP"
ls -lh "$ZIP"
echo "== Done: $ZIP =="

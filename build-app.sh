#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="NetXD"
APP_BUNDLE="$PROJECT_DIR/dist/$APP_NAME.app"

cd "$PROJECT_DIR"
swift build -c release --disable-sandbox

mkdir -p "$PROJECT_DIR/dist"
if [ -e "$APP_BUNDLE" ]; then
    rm -rf "$PROJECT_DIR/dist/$APP_NAME.app.previous"
    mv "$APP_BUNDLE" "$PROJECT_DIR/dist/$APP_NAME.app.previous"
fi
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp ".build/release/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/NetXD.icns" "$APP_BUNDLE/Contents/Resources/NetXD.icns"
/usr/bin/ditto --norsrc --noextattr --noqtn --noacl \
    "$PROJECT_DIR/Vendor/DJOneHub" "$APP_BUNDLE/Contents/Resources/DJOneHub"
chmod 755 \
    "$APP_BUNDLE/Contents/Resources/DJOneHub/bin/djonehub-macos" \
    "$APP_BUNDLE/Contents/Resources/DJOneHub/lib/libusb-1.0.0.dylib"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"
codesign --force --deep --sign - "$APP_BUNDLE"

echo "应用已生成：$APP_BUNDLE"

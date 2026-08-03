#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="NetXD"
APP_BUNDLE="$PROJECT_DIR/dist/$APP_NAME.app"
APP_BUILD="$PROJECT_DIR/dist/$APP_NAME.building"
APP_BACKUP="$PROJECT_DIR/dist/$APP_NAME.previous"
LEGACY_APP_BACKUP="$PROJECT_DIR/dist/$APP_NAME.app.previous"
SIGN_IDENTITY="${NETXD_CODE_SIGN_IDENTITY:--}"

cd "$PROJECT_DIR"
swift build -c release --disable-sandbox

mkdir -p "$PROJECT_DIR/dist"
rm -rf "$APP_BUILD"
mkdir -p "$APP_BUILD/Contents/MacOS" "$APP_BUILD/Contents/Resources"
cp ".build/release/$APP_NAME" "$APP_BUILD/Contents/MacOS/$APP_NAME"

cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUILD/Contents/Info.plist"
cp "$PROJECT_DIR/Resources/NetXD.icns" "$APP_BUILD/Contents/Resources/NetXD.icns"
/usr/bin/ditto --norsrc --noextattr --noqtn --noacl \
    "$PROJECT_DIR/Vendor/DJOneHub" "$APP_BUILD/Contents/Resources/DJOneHub"
chmod 755 \
    "$APP_BUILD/Contents/Resources/DJOneHub/bin/djonehub-macos" \
    "$APP_BUILD/Contents/Resources/DJOneHub/lib/libusb-1.0.0.dylib"
printf 'APPL????' > "$APP_BUILD/Contents/PkgInfo"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUILD"

# Keep backups out of an .app directory so LaunchServices and TCC never see two
# applications with the same bundle identifier. The replacement is done only
# after the new bundle has built and signed successfully.
rm -rf "$APP_BACKUP"
rm -rf "$LEGACY_APP_BACKUP"
if [ -e "$APP_BUNDLE" ]; then
    mv "$APP_BUNDLE" "$APP_BACKUP"
fi
mv "$APP_BUILD" "$APP_BUNDLE"
rm -rf "$APP_BACKUP"

echo "应用已生成：$APP_BUNDLE"

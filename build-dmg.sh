#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
DMG_NAME="NetXD-macOS-arm64.dmg"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/netxd-dmg.XXXXXX")"

cleanup() {
    rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

"$PROJECT_DIR/build-app.sh"
mkdir -p "$STAGING_DIR"
/usr/bin/ditto "$PROJECT_DIR/dist/NetXD.app" "$STAGING_DIR/NetXD.app"
ln -s /Applications "$STAGING_DIR/Applications"
cp "$PROJECT_DIR/docs/INSTALL.md" "$STAGING_DIR/安装说明.md"
cp "$PROJECT_DIR/THIRD_PARTY_NOTICES.md" "$STAGING_DIR/第三方声明.md"

mkdir -p "$PROJECT_DIR/dist"
hdiutil create \
    -volname "NetXD" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$PROJECT_DIR/dist/$DMG_NAME"

shasum -a 256 "$PROJECT_DIR/dist/$DMG_NAME" \
    > "$PROJECT_DIR/dist/$DMG_NAME.sha256"

echo "DMG 已生成：$PROJECT_DIR/dist/$DMG_NAME"

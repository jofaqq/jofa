#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Jofa"               # 可执行文件名
BUNDLE_NAME="Jofa"            # 应用包名（路径里不出现中文；中文名「九法」只在偏好设置和关于页里说明）
DMG_NAME="Jofa"
BUNDLE_ID="com.zoomdraw.app"
VERSION="8.5.0"
ARCH=$(uname -m)

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT_DIR/.build"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$BUNDLE_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"
DMG_PATH="$DIST_DIR/$DMG_NAME-$VERSION.dmg"

echo "==> 1/5 清理旧产物"
rm -rf "$DIST_DIR"/*.app "$DIST_DIR"/Jofa-*.dmg "$DIST_DIR/_stage" "$DIST_DIR/AppIcon.iconset"
mkdir -p "$MACOS_DIR" "$RES_DIR"

echo "==> 2/5 编译 release"
cd "$ROOT_DIR"
mkdir -p "$DIST_DIR"
EXEC_PATH="$DIST_DIR/$APP_NAME"
xcrun swiftc -O \
    -framework AppKit -framework Carbon -framework ScreenCaptureKit \
    -framework AVFoundation -framework CoreMedia -framework ImageIO \
    -framework QuickLookThumbnailing -framework WebKit -framework Quartz \
    -o "$EXEC_PATH" \
    $(find Sources/ZoomDraw -name '*.swift')

echo "==> 3/5 组装 .app bundle"
cp "$EXEC_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS/Info.plist"
# 右键菜单「新建 Word / Excel / PowerPoint」用的空白模板
cp -R "$ROOT_DIR/Resources/Templates" "$RES_DIR/Templates"

# 图标：Resources/AppIcon.png 是 1024×1024 的成品（圆角方块只占 824×824，四周留白，与系统图标等大）
ICONSET="$DIST_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
PNG_TMP="$ROOT_DIR/Resources/AppIcon.png"
if [[ -f "$PNG_TMP" ]] && command -v sips >/dev/null && command -v iconutil >/dev/null; then
    for sz in 16 32 64 128 256 512 1024; do
        sips -z "$sz" "$sz" "$PNG_TMP" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    done
    # 复制 @2x
    cp "$ICONSET/icon_32x32.png"   "$ICONSET/icon_16x16@2x.png"
    cp "$ICONSET/icon_64x64.png"   "$ICONSET/icon_32x32@2x.png"
    cp "$ICONSET/icon_256x256.png" "$ICONSET/icon_128x128@2x.png"
    cp "$ICONSET/icon_512x512.png" "$ICONSET/icon_256x256@2x.png"
    cp "$ICONSET/icon_1024x1024.png" "$ICONSET/icon_512x512@2x.png"
    rm -f "$ICONSET/icon_64x64.png" "$ICONSET/icon_1024x1024.png"
    iconutil -c icns "$ICONSET" -o "$RES_DIR/AppIcon.icns" || true
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$CONTENTS/Info.plist" 2>/dev/null || \
    /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile AppIcon" "$CONTENTS/Info.plist"
fi
rm -rf "$ICONSET"

# 临时签名（ad-hoc），让 Gatekeeper 第一次能够运行
codesign --force --deep --sign - "$APP_DIR" || true

echo "==> 4/5 验证 .app"
ls -la "$APP_DIR/Contents/MacOS"
plutil -lint "$CONTENTS/Info.plist"

echo "==> 5/5 制作 DMG"
DMG_TMP="$DIST_DIR/_tmp.dmg"
DMG_VOL="$BUNDLE_NAME"
STAGE="$DIST_DIR/_stage"
mkdir -p "$STAGE"
cp -R "$APP_DIR" "$STAGE/"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "$DMG_VOL" -srcfolder "$STAGE" -ov -format UDZO "$DMG_PATH"
rm -rf "$STAGE" "$DMG_TMP"
# 裸可执行文件只是中间产物（已复制进 .app），删掉避免 dist/ 里堆积
rm -f "$EXEC_PATH"

echo ""
echo "✅ 构建完成"
echo "  App : $APP_DIR"
echo "  DMG : $DMG_PATH"

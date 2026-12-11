#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="PicPicker"
BUNDLE_ID="com.tristan.picpicker"
VERSION="6.0"
BUILD_NUMBER="6"

echo "==> 编译 release"
swift build -c release
BIN_PATH=$(swift build -c release --show-bin-path)

BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

mkdir -p "$MACOS" "$RESOURCES"

echo "==> 复制可执行文件"
TEMP_BIN="$MACOS/.$APP_NAME.new.$$"
cp "$BIN_PATH/picpicker" "$TEMP_BIN"
chmod +x "$TEMP_BIN"
mv -f "$TEMP_BIN" "$MACOS/$APP_NAME"

echo "==> 生成图标"
ICONSET="$BUILD_DIR/AppIcon.iconset"
if [ ! -f "$BUILD_DIR/AppIcon.icns" ] || [ tools/make_icon.py -nt "$BUILD_DIR/AppIcon.icns" ]; then
  python3 tools/make_icon.py "$ICONSET" >/dev/null
  cp "$BUILD_DIR/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

echo "==> 写入 Info.plist"
cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Picpicker选片</string>
    <key>CFBundleDisplayName</key><string>Picpicker选片 V6</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticTermination</key><true/>
    <key>NSHumanReadableCopyright</key><string>PicPicker</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> 签名（ad-hoc）"
codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || \
  echo "    签名失败，App 仍可在本机运行"

echo "==> 注册到 Launch Services"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "$(pwd)/$APP_DIR" >/dev/null 2>&1 || true

echo "已生成 $(pwd)/$APP_DIR"

INSTALL_DIR="${PICPICKER_APP_DIR:-$HOME/Applications}"
if [ "${PICPICKER_INSTALL_APP:-1}" = "1" ]; then
  mkdir -p "$INSTALL_DIR"
  TARGET="$INSTALL_DIR/$APP_NAME.app"
  STAGE="$INSTALL_DIR/.$APP_NAME.stage.$$"
  /usr/bin/ditto "$APP_DIR" "$STAGE"
  if [ -e "$TARGET" ]; then
    /bin/mv "$TARGET" "$INSTALL_DIR/.$APP_NAME.old.$$"
    /bin/rm -rf "$INSTALL_DIR/.$APP_NAME.old.$$"
  fi
  /bin/mv "$STAGE" "$TARGET"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$TARGET" >/dev/null 2>&1 || true
  echo "已安装到 $TARGET"
else
  echo "已跳过安装（设置 PICPICKER_INSTALL_APP=1 可安装到 ~/Applications）"
fi

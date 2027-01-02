#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="PicPicker"
BUNDLE_ID="com.tristan.picpicker"
VERSION="12.1"
BUILD_NUMBER="1"

echo "==> 编译 release"
swift build -c release
BIN_PATH=$(swift build -c release --show-bin-path)

BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
PLUGINS="$CONTENTS/PlugIns"
FINDER_EXT="$PLUGINS/PicPickerFinderSync.appex"
FINDER_EXT_MACOS="$FINDER_EXT/Contents/MacOS"

mkdir -p "$MACOS" "$RESOURCES" "$FINDER_EXT_MACOS"

echo "==> 复制可执行文件"
TEMP_BIN="$MACOS/.$APP_NAME.new.$$"
cp "$BIN_PATH/picpicker" "$TEMP_BIN"
chmod +x "$TEMP_BIN"
mv -f "$TEMP_BIN" "$MACOS/$APP_NAME"

echo "==> 编译 Finder 文件夹右键扩展"
swiftc -parse-as-library -module-name PicPickerFinderSync \
  -framework AppKit -framework FinderSync \
  -Xlinker -e -Xlinker _NSExtensionMain \
  Sources/PicPickerFinderSync/FinderSyncExt.swift \
  -o "$FINDER_EXT_MACOS/PicPickerFinderSync"
chmod +x "$FINDER_EXT_MACOS/PicPickerFinderSync"

echo "==> 生成图标"
ICONSET="$BUILD_DIR/AppIcon.iconset"
if [ ! -f "$BUILD_DIR/AppIcon.icns" ] || [ tools/make_icon.py -nt "$BUILD_DIR/AppIcon.icns" ]; then
  python3 tools/make_icon.py "$ICONSET" >/dev/null
  cp "$BUILD_DIR/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

echo "==> 打包视觉加速后端"
BACKEND_SRC="$RESOURCES/backend"
if [ -d "$BACKEND_SRC" ]; then
  python3 - "$BACKEND_SRC" <<'PY'
import os, shutil, sys
shutil.rmtree(sys.argv[1], ignore_errors=True)
PY
fi
mkdir -p "$BACKEND_SRC"
cp backend/face.py backend/photo.py backend/server.py "$BACKEND_SRC/"
cp backend/bench.py backend/consistency_test.py "$BACKEND_SRC/" 2>/dev/null || true

echo "==> 打包启动音效"
if [ -f startup.m4a ]; then
  cp startup.m4a "$RESOURCES/startup.m4a"
else
  echo "    未找到 startup.m4a，跳过启动音效"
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
    <key>CFBundleDisplayName</key><string>Picpicker选片 V$VERSION</string>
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
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleURLName</key><string>com.tristan.picpicker.open-folder</string>
            <key>CFBundleURLSchemes</key><array><string>picpicker</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> 写入 Finder 扩展 Info.plist"
cat > "$FINDER_EXT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
    <key>CFBundleExecutable</key><string>PicPickerFinderSync</string>
    <key>CFBundleIdentifier</key><string>com.tristan.picpicker.finder-sync</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>PicPicker Finder Sync</string>
    <key>CFBundlePackageType</key><string>XPC!</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionAttributes</key><dict/>
        <key>NSExtensionPointIdentifier</key><string>com.apple.FinderSync</string>
    <key>NSExtensionPrincipalClass</key><string>PicPickerFinderSync.FinderSyncExt</string>
    </dict>
</dict>
</plist>
PLIST

echo "==> 签名（ad-hoc）"
/usr/bin/xattr -cr "$FINDER_EXT"
codesign --force --sign - --entitlements Sources/PicPickerFinderSync/Entitlements.plist \
  "$FINDER_EXT" >/dev/null 2>&1
/usr/bin/xattr -cr "$APP_DIR"
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || \
  echo "    主应用签名失败，Finder 扩展可能无法加载"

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
  /usr/bin/xattr -cr "$STAGE"
  codesign --force --sign - --entitlements Sources/PicPickerFinderSync/Entitlements.plist \
    "$STAGE/Contents/PlugIns/PicPickerFinderSync.appex" >/dev/null 2>&1
  codesign --force --sign - "$STAGE" >/dev/null 2>&1
  codesign --verify --deep --strict "$STAGE"
  if [ -e "$TARGET" ]; then
    /bin/mv "$TARGET" "$INSTALL_DIR/.$APP_NAME.old.$$"
    /bin/rm -rf "$INSTALL_DIR/.$APP_NAME.old.$$"
  fi
  /bin/mv "$STAGE" "$TARGET"
  /usr/bin/xattr -cr "$TARGET"
  codesign --verify --deep --strict "$TARGET"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -f "$TARGET" >/dev/null 2>&1 || true
  /usr/bin/pluginkit -a "$TARGET/Contents/PlugIns/PicPickerFinderSync.appex" || true
  /usr/bin/pluginkit -e use -i com.tristan.picpicker.finder-sync || true
  echo "已安装到 $TARGET"
else
  echo "已跳过安装（设置 PICPICKER_INSTALL_APP=1 可安装到 ~/Applications）"
fi

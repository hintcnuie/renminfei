#!/bin/sh
# 把窗口版源码打包成 macOS .app（通用二进制：x86_64 + arm64）
# 用法：./package.sh
set -e
cd "$(dirname "$0")"

SRC=renminfei.mm
APP=build/中国人民飞.app
ICON="/Users/think/Doubao/chats/2026-12-12/new-chat-7/build/中国人民飞.app/Contents/Resources/AppIcon.icns"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

FLAGS="-std=c++11 -O2 -fobjc-arc -Wall -Wextra -framework Cocoa -framework ImageIO -framework AVFoundation"

echo "编译 x86_64 切片..."
clang++ $FLAGS -arch x86_64 "$SRC" -o /tmp/rf-x86_64
echo "编译 arm64 切片..."
clang++ $FLAGS -arch arm64 "$SRC" -o /tmp/rf-arm64

echo "合成通用二进制..."
lipo -create /tmp/rf-x86_64 /tmp/rf-arm64 -o "$APP/Contents/MacOS/renminfei"
rm -f /tmp/rf-x86_64 /tmp/rf-arm64

# 图标（沿用工程里现成的 AppIcon.icns）
if [ -f "$ICON" ]; then cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"; fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>C++创作中国人民飞</string>
  <key>CFBundleDisplayName</key><string>中国人民飞</string>
  <key>CFBundleExecutable</key><string>renminfei</string>
  <key>CFBundleIdentifier</key><string>local.renminfei.game</string>
  <key>CFBundleVersion</key><string>1.0</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>10.13</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>文本文件</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.plain-text</string>
        <string>public.markdown</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "临时签名（ad-hoc）..."
codesign --force --sign - --deep "$APP"

echo "打包完成: $APP"

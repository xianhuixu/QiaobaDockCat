#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
SRC_ROOT="$ROOT/DockCatApp/DockCat"
BUILD_DIR="$ROOT/build"
APP_NAME="乔巴桌宠"
EXEC_NAME="DockCat"
APP_BUNDLE="$BUILD_DIR/${APP_NAME}.app"
SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"

echo "==> Cleaning build directory: $BUILD_DIR"
rm -rf "$APP_BUNDLE" "$BUILD_DIR/AppIcon.iconset"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

echo "==> Generating AppIcon.icns from Qiaoba iconset..."
ICONSET="$BUILD_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
ASSET_ICON="$SRC_ROOT/Resources/Assets.xcassets/AppIcon.appiconset"
cp "$ASSET_ICON/icon_16x16.png" "$ICONSET/icon_16x16.png"
cp "$ASSET_ICON/icon_16x16@2x.png" "$ICONSET/icon_16x16@2x.png"
cp "$ASSET_ICON/icon_32x32.png" "$ICONSET/icon_32x32.png"
cp "$ASSET_ICON/icon_32x32@2x.png" "$ICONSET/icon_32x32@2x.png"
cp "$ASSET_ICON/icon_128x128.png" "$ICONSET/icon_128x128.png"
cp "$ASSET_ICON/icon_128x128@2x.png" "$ICONSET/icon_128x128@2x.png"
cp "$ASSET_ICON/icon_256x256.png" "$ICONSET/icon_256x256.png"
cp "$ASSET_ICON/icon_256x256@2x.png" "$ICONSET/icon_256x256@2x.png"
cp "$ASSET_ICON/icon_512x512.png" "$ICONSET/icon_512x512.png"
cp "$ASSET_ICON/icon_512x512@2x.png" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Copying bundle resources (DefaultCat, Outing, AppIcon)..."
cp -R "$SRC_ROOT/Resources/DefaultCat" "$APP_BUNDLE/Contents/Resources/DefaultCat"
cp -R "$SRC_ROOT/Resources/Outing" "$APP_BUNDLE/Contents/Resources/Outing"
cp -R "$SRC_ROOT/Resources/AppIcon" "$APP_BUNDLE/Contents/Resources/AppIcon"

echo "==> Rendering Info.plist..."
python3 - "$SRC_ROOT/Info.plist" "$APP_BUNDLE/Contents/Info.plist" "$EXEC_NAME" "$APP_NAME" <<'PY'
import sys, plistlib
src, dst, exec_name, display_name = sys.argv[1:5]
with open(src, "rb") as f:
    pl = plistlib.load(f)
pl["CFBundleDevelopmentRegion"] = "zh_CN"
pl["CFBundleExecutable"] = exec_name
pl["CFBundleIdentifier"] = "com.lion.QiaobaDockCat"
pl["CFBundleName"] = display_name
pl["CFBundleDisplayName"] = display_name
pl["CFBundlePackageType"] = "APPL"
pl["CFBundleShortVersionString"] = "1.0.0"
pl["CFBundleVersion"] = "1"
pl["CFBundleIconFile"] = "AppIcon"
pl["LSMinimumSystemVersion"] = "12.0"
pl["NSHighResolutionCapable"] = True
if "NSAppleEventsUsageDescription" not in pl:
    pl["NSAppleEventsUsageDescription"] = "乔巴桌宠需要此权限以便为您快速创建系统「备忘录」或在「终端」中续接 Kimi Code 对话。"
with open(dst, "wb") as f:
    plistlib.dump(pl, f)
PY

echo "==> Compiling Swift sources with swiftc (MacOSX26.5.sdk, Swift 6, arm64)..."
SWIFT_FILES=()
while IFS= read -r file; do
    SWIFT_FILES+=("$file")
done < <(find "$SRC_ROOT" -name "*.swift" | sort)

echo "    Found ${#SWIFT_FILES[@]} Swift source files"
swiftc \
    -O \
    -sdk "$SDK" \
    -target arm64-apple-macosx12.0 \
    -swift-version 6 \
    -module-name DockCat \
    -framework AppKit \
    -framework SwiftUI \
    -framework Combine \
    -framework UniformTypeIdentifiers \
    -o "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME" \
    "${SWIFT_FILES[@]}"

echo "==> Ad-hoc code signing bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Build succeeded: $APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"

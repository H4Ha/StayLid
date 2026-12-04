#!/bin/bash
# ============================================================
#  StayLid — Build & DMG Packaging Script
#
#  Usage:
#    ./scripts/build.sh        # Build Universal .app (arm64 + x86_64)
#    ./scripts/build.sh dmg    # Build .app and create DMG installer
#
#  Requires only Xcode Command Line Tools (xcode-select --install).
# ============================================================

set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
APP_NAME="StayLid"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
INFO_PLIST="$PROJECT_DIR/Resources/Info.plist"
/usr/bin/plutil -lint "$INFO_PLIST" >/dev/null
MIN_MACOS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$INFO_PLIST")
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")
EXECUTABLE=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$INFO_PLIST")
ICON=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$INFO_PLIST")
if [ "$MIN_MACOS" != "11.0" ] || [ "$EXECUTABLE" != "$APP_NAME" ] || [ "$ICON" != "AppIcon.icns" ]; then
    echo "Info.plist must declare macOS 11.0, the StayLid executable, and AppIcon.icns" >&2
    exit 1
fi

echo "🔧 Building $APP_NAME v$VERSION..."

# 1. Clean build directory
rm -rf "$BUILD_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

# 2. Compile Universal Binary (arm64 + x86_64, minOS 11.0)
for ARCH in arm64 x86_64; do
    echo "📝 Compiling $APP_NAME ($ARCH)..."
    swiftc -O -swift-version 5 \
        -target "$ARCH-apple-macos$MIN_MACOS" \
        -o "$TMP_DIR/${APP_NAME}_${ARCH}" \
        "$PROJECT_DIR/Sources/StayLidCore.swift" \
        "$PROJECT_DIR/Sources/StayLid.swift" \
        -framework Cocoa -framework SwiftUI -framework Carbon -framework IOKit -framework ServiceManagement -framework UserNotifications
done
lipo -create "$TMP_DIR/${APP_NAME}_arm64" "$TMP_DIR/${APP_NAME}_x86_64" -output "$APP_DIR/Contents/MacOS/$APP_NAME"
lipo "$APP_DIR/Contents/MacOS/$APP_NAME" -verify_arch arm64 x86_64
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"

# 3. Bundle metadata, localizations, and MIT license
/usr/bin/plutil -lint "$PROJECT_DIR/Resources/Info.plist" >/dev/null
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
for LANG_CODE in en zh-Hans; do
    LPROJ="$PROJECT_DIR/Resources/$LANG_CODE.lproj"
    /usr/bin/plutil -lint "$LPROJ/InfoPlist.strings" >/dev/null
    cp -R "$LPROJ" "$APP_DIR/Contents/Resources/"
done
cp "$PROJECT_DIR/LICENSE" "$APP_DIR/Contents/Resources/LICENSE"

# 4. Generate AppIcon.icns using built-in sips + iconutil
ICON_SRC="$PROJECT_DIR/Resources/AppIcon.png"
[ -f "$ICON_SRC" ] || ICON_SRC="$PROJECT_DIR/Resources/AppIcon.jpg"
if [ -f "$ICON_SRC" ]; then
    echo "🎨 Generating AppIcon.icns..."
    ICONSET="$TMP_DIR/AppIcon.iconset"
    mkdir -p "$ICONSET"
    for S in 16 32 128 256 512; do
        sips -s format png -z $S $S "$ICON_SRC" --out "$ICONSET/icon_${S}x${S}.png" >/dev/null
        sips -s format png -z $((S * 2)) $((S * 2)) "$ICON_SRC" --out "$ICONSET/icon_${S}x${S}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
else
    echo "AppIcon.png or AppIcon.jpg is required" >&2
    exit 1
fi

# 5. Ad-hoc sign and verify
echo "✍️ Signing..."
xattr -cr "$APP_DIR"
codesign --force --deep --sign - "$APP_DIR"
if codesign --verify --deep --strict "$APP_DIR"; then
    echo "✅ Signature verified"
else
    echo "❌ Signature verification failed"
    exit 1
fi

echo ""
echo "✅ Build complete!"
echo "   App:  $APP_DIR"
echo "   Arch: $(lipo -archs "$APP_DIR/Contents/MacOS/$APP_NAME")"
echo "   Size: $(du -sh "$APP_DIR" | cut -f1)"

# 6. Optional: Create DMG
if [ "${1:-}" = "dmg" ]; then
    echo ""
    echo "📦 Creating DMG installer..."
    DMG_PATH="$BUILD_DIR/${APP_NAME}_v${VERSION}.dmg"
    STAGING="$TMP_DIR/dmg"
    mkdir -p "$STAGING"
    cp -R "$APP_DIR" "$STAGING/"
    ln -s /Applications "$STAGING/Applications"
    cp "$PROJECT_DIR/Resources/QuickStart.txt" "$STAGING/"
    cp "$PROJECT_DIR/LICENSE" "$STAGING/LICENSE.txt"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH" >/dev/null
    hdiutil verify "$DMG_PATH" >/dev/null
    echo "✅ DMG created: ${DMG_PATH} ($(du -sh "$DMG_PATH" | cut -f1))"
fi

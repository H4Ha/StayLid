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
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Helpers"
TMP_DIR="$(mktemp -d)"
MOUNT_DEV=""
cleanup_build() {
    if [ -n "$MOUNT_DEV" ]; then
        hdiutil detach "$MOUNT_DEV" -quiet 2>/dev/null || hdiutil detach "$MOUNT_DEV" -force -quiet 2>/dev/null || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup_build EXIT

# 2. Compile & sign standalone Universal Wake Helper first (v1.5.0 spec B5)
WARNINGS_FLAG="-warnings-as-errors"
if [ "${STAYLID_ALLOW_WARNINGS:-0}" = "1" ]; then WARNINGS_FLAG=""; fi
HELPER_BIN="$TMP_DIR/staylid-wake-helper"
for ARCH in arm64 x86_64; do
    echo "🔐 Compiling staylid-wake-helper ($ARCH)..."
    swiftc -O -swift-version 5 $WARNINGS_FLAG \
        -target "$ARCH-apple-macos$MIN_MACOS" \
        -o "$TMP_DIR/staylid-wake-helper_${ARCH}" \
        "$PROJECT_DIR/Sources/WakeHelperShared.swift" \
        "$PROJECT_DIR/Sources/StayLidWakeHelper.swift" \
        -framework CoreFoundation -framework IOKit
done
lipo -create "$TMP_DIR/staylid-wake-helper_arm64" "$TMP_DIR/staylid-wake-helper_x86_64" -output "$HELPER_BIN"
lipo "$HELPER_BIN" -verify_arch arm64 x86_64
chmod +x "$HELPER_BIN"
codesign --force --sign - --identifier io.github.h4ha.staylid.wake-helper -o runtime "$HELPER_BIN"

DIGEST="$(/usr/bin/shasum -a 256 "$HELPER_BIN" | cut -d' ' -f1)"
if ! printf '%s\n' "$DIGEST" | grep -Eq '^[0-9a-f]{64}$'; then
    echo "❌ Invalid wake helper SHA-256 digest: $DIGEST" >&2
    exit 1
fi
cat > "$TMP_DIR/WakeHelperDigest.swift" <<EOF
enum WakeHelperBuild {
    static let expectedSHA256: String? = "$DIGEST"
    static let compatibleReleasedSHA256s: Set<String> = []
}
EOF

# 3. Compile Universal App Binary with pinned helper digest (arm64 + x86_64, minOS 11.0, zero warnings)
for ARCH in arm64 x86_64; do
    echo "📝 Compiling $APP_NAME ($ARCH)..."
    swiftc -O -swift-version 5 $WARNINGS_FLAG \
        -target "$ARCH-apple-macos$MIN_MACOS" \
        -o "$TMP_DIR/${APP_NAME}_${ARCH}" \
        "$PROJECT_DIR/Sources/StayLidCore.swift" \
        "$PROJECT_DIR/Sources/WakeHelperShared.swift" \
        "$TMP_DIR/WakeHelperDigest.swift" \
        "$PROJECT_DIR/Sources/StayLid.swift" \
        -framework Cocoa -framework SwiftUI -framework Carbon -framework IOKit -framework ServiceManagement -framework UserNotifications
done
lipo -create "$TMP_DIR/${APP_NAME}_arm64" "$TMP_DIR/${APP_NAME}_x86_64" -output "$APP_DIR/Contents/MacOS/$APP_NAME"
lipo "$APP_DIR/Contents/MacOS/$APP_NAME" -verify_arch arm64 x86_64
chmod +x "$APP_DIR/Contents/MacOS/$APP_NAME"
cp "$HELPER_BIN" "$APP_DIR/Contents/Helpers/staylid-wake-helper"
chmod 0755 "$APP_DIR/Contents/Helpers/staylid-wake-helper"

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

# 5. Ad-hoc sign outer bundle WITHOUT --deep (preserving nested helper signature & digest) and verify
echo "✍️ Signing..."
xattr -cr "$APP_DIR"
codesign --force --sign - "$APP_DIR"
if codesign --verify --deep --strict "$APP_DIR"; then
    echo "✅ Signature verified"
else
    echo "❌ Signature verification failed"
    exit 1
fi

# 5b. Final build-time digest, linkage, and no-spawn stakes (v1.5.0 spec B5, B12.6)
BUNDLED_HELPER="$APP_DIR/Contents/Helpers/staylid-wake-helper"
BUNDLED_DIGEST="$(/usr/bin/shasum -a 256 "$BUNDLED_HELPER" | cut -d' ' -f1)"
if [ "$BUNDLED_DIGEST" != "$DIGEST" ]; then
    echo "❌ Bundled wake helper digest mismatch: expected $DIGEST, got $BUNDLED_DIGEST" >&2
    exit 1
fi
if ! LC_ALL=C grep -a -q "$DIGEST" "$APP_DIR/Contents/MacOS/$APP_NAME"; then
    echo "❌ Main app binary does not contain pinned wake helper digest $DIGEST" >&2
    exit 1
fi
if otool -L "$BUNDLED_HELPER" | grep -Eq '/Foundation\.framework|/AppKit\.framework|/Cocoa\.framework|/SwiftUI\.framework|libswiftFoundation'; then
    echo "❌ Wake helper links forbidden framework (Foundation/AppKit/Cocoa/SwiftUI):" >&2
    otool -L "$BUNDLED_HELPER" >&2
    exit 1
fi
if nm -u "$BUNDLED_HELPER" | grep -Eq '(^|[^A-Za-z0-9_])_?(exec[a-z]*|posix_spawn[a-z]*|fork|vfork|system|popen|dlopen)([^A-Za-z0-9_]|$)'; then
    echo "❌ Wake helper imports forbidden process-spawning/dlopen symbol:" >&2
    nm -u "$BUNDLED_HELPER" | grep -E '(^|[^A-Za-z0-9_])_?(exec[a-z]*|posix_spawn[a-z]*|fork|vfork|system|popen|dlopen)([^A-Za-z0-9_]|$)' >&2
    exit 1
fi
echo "🔐 Wake Helper verified: sha256:${DIGEST:0:16}… ($(lipo -archs "$BUNDLED_HELPER"), $(du -sh "$BUNDLED_HELPER" | cut -f1))"

echo ""
echo "✅ Build complete!"
echo "   App:  $APP_DIR"
echo "   Arch: $(lipo -archs "$APP_DIR/Contents/MacOS/$APP_NAME")"
echo "   Size: $(du -sh "$APP_DIR" | cut -f1)"

# 6. Optional: Create DMG
if [ "${1:-}" = "dmg" ]; then
    echo ""
    echo "📦 Creating styled DMG installer..."
    DMG_PATH="$BUILD_DIR/${APP_NAME}_v${VERSION}.dmg"
    STAGING="$TMP_DIR/dmg"
    mkdir -p "$STAGING"
    cp -R "$APP_DIR" "$STAGING/"
    STAGED_DIGEST="$(/usr/bin/shasum -a 256 "$STAGING/$APP_NAME.app/Contents/Helpers/staylid-wake-helper" | cut -d' ' -f1)"
    if [ "$STAGED_DIGEST" != "$DIGEST" ]; then
        echo "❌ Staged DMG wake helper digest mismatch: expected $DIGEST, got $STAGED_DIGEST" >&2
        exit 1
    fi
    ln -s /Applications "$STAGING/Applications"

    BG_SRC="$PROJECT_DIR/Resources/dmg-background.tiff"
    if [ -f "$BG_SRC" ]; then
        mkdir -p "$STAGING/.background"
        cp "$BG_SRC" "$STAGING/.background/background.tiff"
    fi

    RW_DMG="$TMP_DIR/${APP_NAME}_rw.dmg"
    DMG_TMP="$TMP_DIR/${APP_NAME}_v${VERSION}.dmg"
    hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -ov -format UDRW "$RW_DMG" >/dev/null

    ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
    MOUNT_DEV="$(echo "$ATTACH_OUT" | awk '/Apple_HFS/ {print $1; exit}')"
    MOUNT_DIR="$(echo "$ATTACH_OUT" | awk -F'\t' '/Apple_HFS/ {print $NF; exit}')"
    VOL_NAME="$(basename "$MOUNT_DIR")"

    if [ -f "$APP_DIR/Contents/Resources/AppIcon.icns" ]; then
        cp "$APP_DIR/Contents/Resources/AppIcon.icns" "$MOUNT_DIR/.VolumeIcon.icns"
        if command -v SetFile >/dev/null 2>&1; then
            SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
        fi
    fi

    if [ -f "$MOUNT_DIR/.background/background.tiff" ]; then
        chflags hidden "$MOUNT_DIR/.background" 2>/dev/null || true
        if osascript <<APPLESCRIPT >/dev/null 2>&1
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 140, 880, 628}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 88
        set text size of opts to 12
        set label position of opts to bottom
        set shows icon preview of opts to false
        set shows item info of opts to false
        set background picture of opts to file ".background:background.tiff"
        set position of item "${APP_NAME}.app" of container window to {200, 244}
        set position of item "Applications" of container window to {480, 244}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
        then
            echo "🎨 Styled Finder layout applied"
        else
            echo "⚠️ Finder styling skipped (headless environment); DMG remains functional"
        fi
    fi

    sync
    sleep 1
    hdiutil detach "$MOUNT_DEV" -quiet || hdiutil detach "$MOUNT_DEV" -force -quiet
    MOUNT_DEV=""

    hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -ov -o "$DMG_TMP" >/dev/null
    hdiutil verify "$DMG_TMP" >/dev/null
    mv -f "$DMG_TMP" "$DMG_PATH"
    SHA_PATH="${DMG_PATH}.sha256"
    (cd "$BUILD_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$SHA_PATH")")
    (cd "$BUILD_DIR" && shasum -a 256 -c "$(basename "$SHA_PATH")" >/dev/null)
    echo "✅ DMG created: ${DMG_PATH} ($(du -sh "$DMG_PATH" | cut -f1))"
    echo "🔐 SHA-256:     $(cut -d' ' -f1 "$SHA_PATH") (${SHA_PATH})"
fi

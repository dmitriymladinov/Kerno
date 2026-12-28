#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Kerno"
APP_BUNDLE="dist/${APP_NAME}.app"
DMG_PATH="dist/${APP_NAME}.dmg"
SIGN_IDENTITY="${SIGN_IDENTITY:-Kerno Local Signing}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
SDK_PATH="$(xcrun --show-sdk-path)"
SDK_VER="$(xcrun --show-sdk-version)"

DO_INSTALL=0
DO_DMG=0
for arg in "$@"; do
    case "$arg" in
        --install) DO_INSTALL=1 ;;
        --dmg) DO_DMG=1 ;;
    esac
done

echo "==> Building optimized Release binary (macOS 14.0+ Universal arm64 + x86_64, SDK ${SDK_VER})..."
SWIFT_OPT_FLAGS=(
    -Xswiftc -O
    -Xswiftc -whole-module-optimization
    -Xswiftc -sdk -Xswiftc "$SDK_PATH"
    -Xlinker -dead_strip
    -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$SDK_VER"
)

if swift build -c release --arch arm64 --arch x86_64 "${SWIFT_OPT_FLAGS[@]}"; then
    BIN_PATH="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/${APP_NAME}"
else
    echo "==> Falling back to arm64-only optimized build..."
    swift build -c release "${SWIFT_OPT_FLAGS[@]}"
    BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
fi
test -x "$BIN_PATH"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf dist
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"
cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

# Strip local/debug symbols from both Universal slices for smaller footprint & faster launch
strip -x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp Info.plist "${APP_BUNDLE}/Contents/Info.plist"
cp Resources/AppIcon.icns "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
if [ -f Resources/Assets.car ]; then
    cp Resources/Assets.car "${APP_BUNDLE}/Contents/Resources/Assets.car"
fi
cp Resources/offline_translate_worker.py "${APP_BUNDLE}/Contents/Resources/offline_translate_worker.py"
chmod +x "${APP_BUNDLE}/Contents/Resources/offline_translate_worker.py"
cp Resources/setup_offline_translator.sh "${APP_BUNDLE}/Contents/Resources/setup_offline_translator.sh"
chmod +x "${APP_BUNDLE}/Contents/Resources/setup_offline_translator.sh"

# Interface languages. A broken file stops the build instead of showing English text.
plutil -lint -s Resources/Localization/*.lproj/*.strings
cp -R Resources/Localization/*.lproj "${APP_BUNDLE}/Contents/Resources/"
plutil -convert binary1 "${APP_BUNDLE}"/Contents/Resources/*.lproj/*.strings
if [ -d "$HOME/Library/Application Support/com.kerno.app/offline-translator" ]; then
    cp Resources/offline_translate_worker.py "$HOME/Library/Application Support/com.kerno.app/offline-translator/worker.py"
fi

# Verify only standard macOS system libraries are linked
echo "==> Verifying architectures and system-only linkages..."
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
if otool -L "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" | grep -E "^\t" | grep -vE "^\t(/System/Library/|/usr/lib/)"; then
    echo "ERROR: Unexpected non-system dynamic library dependency detected!" >&2
    exit 1
fi

echo "==> Code signing..."
if security find-identity -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -q "$SIGN_IDENTITY"; then
    codesign --force --deep --keychain "$LOGIN_KEYCHAIN" --entitlements Entitlements.plist --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
    echo "Signing identity '${SIGN_IDENTITY}' not found in login keychain, using ad-hoc signing."
    codesign --force --deep --entitlements Entitlements.plist --sign - "$APP_BUNDLE"
fi

codesign --verify --deep --strict "$APP_BUNDLE"
echo "==> Build & verification succeeded: ${APP_BUNDLE}"
du -sh "${APP_BUNDLE}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

if [[ "$DO_DMG" -eq 1 ]]; then
    echo "==> Packaging compressed installer ${DMG_PATH}..."
    STAGING_DIR="$(mktemp -d)"
    RW_DMG="dist/${APP_NAME}-rw.dmg"
    MOUNT_DIR=""
    cleanup_dmg() {
        if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
            hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
        fi
        rm -rf "$STAGING_DIR" "$RW_DMG"
    }
    trap cleanup_dmg EXIT

    cp -R "$APP_BUNDLE" "${STAGING_DIR}/${APP_NAME}.app"
    ln -s /Applications "${STAGING_DIR}/Applications"
    cp Resources/AppIcon.icns "${STAGING_DIR}/.VolumeIcon.icns"

    rm -f "$RW_DMG" "$DMG_PATH"
    hdiutil create \
        -srcfolder "$STAGING_DIR" \
        -volname "$APP_NAME" \
        -fs HFS+ \
        -format UDRW \
        -ov "$RW_DMG" >/dev/null

    MOUNT_OUTPUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
    MOUNT_DIR="$(echo "$MOUNT_OUTPUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        if command -v SetFile >/dev/null 2>&1; then
            SetFile -a C "$MOUNT_DIR" 2>/dev/null || true
            SetFile -a V "${MOUNT_DIR}/.VolumeIcon.icns" 2>/dev/null || true
        fi
        # Configure clean Finder window layout (best-effort; never fails headless builds)
        osascript <<EOF >/dev/null 2>&1 || true
tell application "Finder"
    tell disk "${APP_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {260, 180, 820, 520}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 108
        set position of item "${APP_NAME}.app" of container window to {155, 165}
        set position of item "Applications" of container window to {405, 165}
        close
        open
        update without registering applications
        delay 0.5
        close
    end tell
end tell
EOF
        sync
        hdiutil detach "$MOUNT_DIR" -quiet || hdiutil detach "$MOUNT_DIR" -force -quiet
        MOUNT_DIR=""
    fi

    hdiutil convert "$RW_DMG" \
        -format UDZO \
        -imagekey zlib-level=9 \
        -o "$DMG_PATH" >/dev/null
    rm -f "$RW_DMG"

    echo "==> Verifying ${DMG_PATH} integrity & signature inside mounted image..."
    hdiutil verify "$DMG_PATH" >/dev/null
    VERIFY_OUT="$(hdiutil attach -readonly -nobrowse "$DMG_PATH")"
    VERIFY_MNT="$(echo "$VERIFY_OUT" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
    codesign --verify --deep --strict "${VERIFY_MNT}/${APP_NAME}.app"
    test -L "${VERIFY_MNT}/Applications"
    hdiutil detach "$VERIFY_MNT" -quiet
    trap - EXIT
    rm -rf "$STAGING_DIR"

    echo "==> Verified installer ready: ${DMG_PATH}"
    ls -lh "$DMG_PATH"
    shasum -a 256 "$DMG_PATH"
fi

if [[ "$DO_INSTALL" -eq 1 ]]; then
    echo "==> Installing to /Applications/${APP_NAME}.app..."
    pkill -x "${APP_NAME}" 2>/dev/null || true
    sleep 0.4
    rm -rf "/Applications/${APP_NAME}.app"
    cp -R "$APP_BUNDLE" "/Applications/${APP_NAME}.app"
    open "/Applications/${APP_NAME}.app"
    echo "==> Installed and launched /Applications/${APP_NAME}.app"
fi

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Kerno"
APP_BUNDLE="dist/${APP_NAME}.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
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
sign_app() {
    if security find-identity -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -q "$SIGN_IDENTITY"; then
        codesign --force --deep --keychain "$LOGIN_KEYCHAIN" --entitlements Entitlements.plist --sign "$SIGN_IDENTITY" "$1"
    else
        echo "Signing identity '${SIGN_IDENTITY}' not found in login keychain, using ad-hoc signing."
        codesign --force --deep --entitlements Entitlements.plist --sign - "$1"
    fi
}
sign_app "$APP_BUNDLE"

codesign --verify --deep --strict "$APP_BUNDLE"
echo "==> Build & verification succeeded: ${APP_BUNDLE}"
du -sh "${APP_BUNDLE}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

# One disk image per Mac type, each with only the code that Mac needs.
make_dmg() {
    local arch="$1" label="$2"
    local dmg="dist/${APP_NAME}-${VERSION}-${label}.dmg"
    local rw="build/${APP_NAME}-${arch}-rw.dmg"
    local stage="build/dmg-stage-${arch}"
    echo "==> Packaging ${dmg}..."
    rm -rf "$stage" "$rw" "$dmg"
    mkdir -p "$stage/.background"
    cp -R "$APP_BUNDLE" "$stage/${APP_NAME}.app"
    lipo "$APP_BUNDLE/Contents/MacOS/${APP_NAME}" -thin "$arch" -output "$stage/${APP_NAME}.app/Contents/MacOS/${APP_NAME}"
    sign_app "$stage/${APP_NAME}.app"
    ln -s /Applications "$stage/Applications"
    cp build/dmg-bg.tiff "$stage/.background/background.tiff"
    cp Resources/AppIcon.icns "$stage/.VolumeIcon.icns"

    hdiutil create -ov -fs HFS+ -format UDRW -volname "$APP_NAME" -srcfolder "$stage" -size 48m "$rw" >/dev/null
    MOUNT_DIR="$(hdiutil attach -readwrite -noverify -noautoopen "$rw" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
    test -n "$MOUNT_DIR"
    SetFile -a C "$MOUNT_DIR"
    SetFile -a V "$MOUNT_DIR/.background"
    chflags hidden "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" || true
    # Finder layout and background, written directly (no Finder automation needed)
    build/.venv/bin/python scripts/make-dmg-dsstore.py "$MOUNT_DIR" "${APP_NAME}.app"
    chflags hidden "$MOUNT_DIR/.DS_Store" || true
    sync
    sleep 1
    hdiutil detach "$MOUNT_DIR" >/dev/null
    MOUNT_DIR=""

    hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -ov -o "$dmg" >/dev/null
    hdiutil verify "$dmg" >/dev/null
    rm -rf "$stage" "$rw"
    ls -lh "$dmg"
    shasum -a 256 "$dmg"
}

if [[ "$DO_DMG" -eq 1 ]]; then
    MOUNT_DIR=""
    trap '[[ -z "$MOUNT_DIR" ]] || hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true' EXIT
    mkdir -p build
    xcrun swiftc -O scripts/make-dmg-bg.swift -o build/make-dmg-bg
    ./build/make-dmg-bg "$APP_NAME" build
    tiffutil -cathidpicheck build/dmg-bg-1x.png build/dmg-bg-2x.png -out build/dmg-bg.tiff
    if [ ! -x build/.venv/bin/python ]; then
        python3 -m venv build/.venv
        build/.venv/bin/pip install --quiet ds-store==1.3.1 mac-alias==2.2.2
    fi
    ARCHS="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/${APP_NAME}")"
    if [[ " $ARCHS " == *" arm64 "* ]]; then make_dmg arm64 Apple-Silicon; fi
    if [[ " $ARCHS " == *" x86_64 "* ]]; then make_dmg x86_64 Intel; fi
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

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
root=""
trap '[[ -z "$root" ]] || hdiutil detach "$root" >/dev/null 2>&1 || true' EXIT

verify() {
    local arch="$1" dmg="dist/Kerno-$version-$2.dmg"
    hdiutil verify "$dmg" >/dev/null 2>&1
    root="$(mktemp -d)"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$root" "$dmg" >/dev/null
    local app="$root/Kerno.app"
    local bin="$app/Contents/MacOS/Kerno"
    test "$(readlink "$root/Applications")" = "/Applications"
    test -s "$root/.background/background.tiff"
    test -s "$root/.DS_Store"
    codesign --verify --deep --strict "$app"
    test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
    test "$(lipo -archs "$bin")" = "$arch"
    test "$(vtool -show-build "$bin" | awk '/minos/ {print $2}')" = 14.0
    for lang in en ru de es fr hi ja ko pt-BR zh-Hans; do
        plutil -lint -s "$app/Contents/Resources/$lang.lproj/"*.strings
    done
    hdiutil detach "$root" >/dev/null
    rmdir "$root" 2>/dev/null || true
    root=""
    echo "Verified $dmg ($arch)"
}

verify arm64 Apple-Silicon
verify x86_64 Intel

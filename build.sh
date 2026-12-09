#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")" && pwd)"
upstream_revision=f08b112e20f15cb392d55c8ad8ec82e831c66a18
upstream="${SPINEVIEWER_SOURCE:-$root/.build/upstream}"

mkdir -p "$root/.build"
if [[ ! -d "$upstream/SpineRuntimes" && -z "${SPINEVIEWER_SOURCE:-}" ]]; then
    if [[ ! -d "$upstream/.git" ]]; then
        git init "$upstream"
        git -C "$upstream" remote add origin https://github.com/ww-rm/SpineViewer.git
    fi
    git -C "$upstream" fetch --depth 1 origin "$upstream_revision"
    git -C "$upstream" checkout --detach FETCH_HEAD
fi
if [[ ! -d "$upstream/SpineRuntimes/SpineRuntime38" ]]; then
    printf '%s\n' "找不到 SpineViewer 运行时源码：$upstream" >&2
    exit 1
fi
upstream="$(cd "$upstream" && pwd)"

work="$(mktemp -d "$root/.build/build.XXXXXXXX")"
bundle_name="SpineViewer Mac.app"
source="$root/app/$bundle_name/Contents"
app="$work/release/$bundle_name"
mkdir -p "$app/Contents/MacOS"
cp "$source/Info.plist" "$app/Contents/"
ditto "$source/Resources" "$app/Contents/Resources"
SPINEVIEWER_SOURCE="$upstream" "$root/legacy/build.sh" -o "$work/legacy"
cp "$work/legacy/SpineLegacy" "$app/Contents/MacOS/"
swiftc -O -target arm64-apple-macos12.0 "$root/Main.swift" "$root/Library.swift" "$root/PreviewWebView.swift" \
    -o "$app/Contents/MacOS/SpineViewerMac"
codesign --force --sign - "$app/Contents/MacOS/SpineLegacy"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$source/Info.plist")"
cp "$root/app/使用说明.txt" "$work/release/"
ln -s /Applications "$work/release/Applications"
dmg="$work/Spine预览Mac-$version.dmg"
hdiutil create -volname "Spine 预览 Mac $version" -srcfolder "$work/release" -fs APFS -format UDZO "$dmg"
hdiutil verify "$dmg"
printf '\n%s\n' "$dmg"

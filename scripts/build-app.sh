#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "$0")/.." && pwd)"
build_root="$project_root/.build"
app_path="$project_root/dist/Codex Usage.app"
export CLANG_MODULE_CACHE_PATH="$build_root/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$build_root/ModuleCache"
mkdir -p "$build_root" "$project_root/dist"

build_arguments=(build --package-path "$project_root" --configuration release --build-system native
    --disable-sandbox --cache-path "$build_root/cache"
    --config-path "$build_root/config" --security-path "$build_root/security")
swift "${build_arguments[@]}"
binary_path="$(swift "${build_arguments[@]}" --show-bin-path)"

# Recreate only this generated bundle, leaving any installed copy untouched.
rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$binary_path/CodexUsage" "$app_path/Contents/MacOS/CodexUsage"
cp "$project_root/Resources/Info.plist" "$app_path/Contents/Info.plist"
swift "$project_root/scripts/make-icon.swift" "$build_root/AppIcon.iconset"
iconutil --convert icns "$build_root/AppIcon.iconset" --output "$app_path/Contents/Resources/AppIcon.icns"
plutil -lint "$app_path/Contents/Info.plist"
codesign --force --sign - --identifier com.codexusage.app "$app_path"
codesign --verify --deep --strict --verbose=2 "$app_path"
ditto -c -k --sequesterRsrc --keepParent "$app_path" "$project_root/dist/Codex Usage.zip"
echo "Built: $app_path"

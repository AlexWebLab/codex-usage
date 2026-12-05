#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="$project_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_root/.build/ModuleCache"
swift build --package-path "$project_root" --build-system native --disable-sandbox \
    --cache-path "$project_root/.build/cache" --config-path "$project_root/.build/config" \
    --security-path "$project_root/.build/security"
binary_path="$(swift build --package-path "$project_root" --build-system native --show-bin-path)"
probe_app="$project_root/.build/Popover Probe.app"
mkdir -p "$probe_app/Contents/MacOS"
cp "$binary_path/CodexUsage" "$probe_app/Contents/MacOS/CodexUsage"
cp "$project_root/Resources/Info.plist" "$probe_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.codexusage.popover-probe' "$probe_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName Codex Usage Probe' "$probe_app/Contents/Info.plist"
codesign --force --sign - "$probe_app"
"$probe_app/Contents/MacOS/CodexUsage" --probe-popover \
    --probe-output "${1:-$project_root/.build/popover-probe.json}" "${@:2}"

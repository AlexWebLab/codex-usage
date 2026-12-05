#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="$project_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$project_root/.build/ModuleCache"
test_arguments=(test --package-path "$project_root" --build-system native --disable-sandbox
    --cache-path "$project_root/.build/cache"
    --config-path "$project_root/.build/config" --security-path "$project_root/.build/security")
developer_dir="$(xcode-select -p)"
testing_frameworks="$developer_dir/Library/Developer/Frameworks"
testing_plugin="$developer_dir/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
# Some standalone CLT releases ship Testing outside SwiftPM's default search paths.
if [[ -d "$testing_frameworks/Testing.framework" ]]; then
    test_arguments+=(-Xswiftc -F -Xswiftc "$testing_frameworks" \
        -Xlinker "-F$testing_frameworks" -Xlinker -rpath -Xlinker "$testing_frameworks")
fi
if [[ -f "$testing_plugin" ]]; then
    test_arguments+=(-Xswiftc -load-plugin-library -Xswiftc "$testing_plugin")
fi
swift "${test_arguments[@]}" "$@"

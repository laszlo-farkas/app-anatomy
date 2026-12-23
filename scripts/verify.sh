#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="${TMPDIR:-/tmp}/appanatomy-clang-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="${TMPDIR:-/tmp}/appanatomy-swift-cache"
swift test --disable-sandbox
xcodegen generate
sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
swift_compiler="$(xcrun --find swiftc)"
mkdir -p .build/native
sources=()
while IFS= read -r source; do sources+=("$source"); done < <(find AppAnatomy SharedDownloadMetadata -name '*.swift' -print | sort)
"$swift_compiler" -swift-version 6 -target "$(uname -m)-apple-macosx26.0" \
    -sdk "$sdk_path" -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
    -o .build/native/AppAnatomy "${sources[@]}"

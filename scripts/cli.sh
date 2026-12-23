#!/bin/bash
# Builds the command-line tool from the same engine sources the application uses.
#
# Not a SwiftPM target: the engine's types are internal, and making them public so a second
# module could see them would turn every field into an API contract for the sake of one tool.
# The verification and smoke tools in this folder are built the same way.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cli
sources=()
while IFS= read -r source; do sources+=("$source"); done < <(find AppAnatomy/Engine SharedDownloadMetadata -name '*.swift' -print | sort)
xcrun swiftc -swift-version 6 -O -target "$(uname -m)-apple-macosx26.0" \
    -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
    -module-cache-path "${TMPDIR:-/tmp}/appanatomy-cli-cache" \
    -o .build/cli/appanatomy CLI/AppAnatomyCLI.swift "${sources[@]}"
printf '%s\n' 'Command-line tool: .build/cli/appanatomy'

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project AppAnatomy.xcodeproj -scheme AppAnatomy \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath .build/release ONLY_ACTIVE_ARCH=NO \
    CODE_SIGNING_ALLOWED=NO build
# Local development signature only. Distribution requires the owner's Developer ID.
codesign --force --sign - --options runtime '.build/release/Build/Products/Release/App Anatomy.app'
codesign --verify --strict '.build/release/Build/Products/Release/App Anatomy.app'
printf '%s\n' 'Local app: .build/release/Build/Products/Release/App Anatomy.app'

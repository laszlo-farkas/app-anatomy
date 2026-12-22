#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
xcodegen generate
xcodebuild -project AppAnatomy.xcodeproj -scheme AppAnatomy \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath .build/local-development ONLY_ACTIVE_ARCH=NO ARCHS="arm64 x86_64" \
    CODE_SIGNING_ALLOWED=NO build

# Never ad-hoc sign the production extension identifier. macOS associates
# its sandbox container with the signer; a later Developer ID release must
# not inherit an incompatible development container.
app='.build/local-development/Build/Products/Release/App Anatomy.app'
preview="$app/Contents/PlugIns/AppAnatomyPreview.appex"
local_id=com.laszlo-farkas.appanatomy.localadhoc
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $local_id" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $local_id.quicklook" "$preview/Contents/Info.plist"
codesign --force --sign - --options runtime --entitlements QuickLookPreview/QuickLookPreview.entitlements "$preview"
codesign --force --sign - --options runtime "$app"
codesign --verify --deep --strict "$app"
printf 'Local app: %s\n' "$app"

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:?Pass release version}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
: "${SIGNING_IDENTITY:?Developer ID Application identity required}"
: "${NOTARY_PROFILE:?Notarization keychain profile required}"
: "${NOTARY_KEYCHAIN:?Notarization keychain path required}"
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate
xcodebuild -project AppAnatomy.xcodeproj -scheme AppAnatomy -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath .build/release CODE_SIGNING_ALLOWED=NO ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
base="$(mktemp -d)"
trap 'rm -rf "$base"' EXIT
stage="$base/distribution"
mkdir -p "$stage" dist/release
app="$stage/App Anatomy.app"
ditto '.build/release/Build/Products/Release/App Anatomy.app' "$app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")" == "$version" ]]
helper="$app/Contents/Helpers/AppAnatomyUpdater"
mcp="$app/Contents/Helpers/AppAnatomyMCP"
preview="$app/Contents/PlugIns/AppAnatomyPreview.appex"
preview_binary="$preview/Contents/MacOS/AppAnatomyPreview"
preview_entitlements="QuickLookPreview/QuickLookPreview.entitlements"
# A development bundle must never be published under the release tag.
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")" == com.laszlo-farkas.appanatomy ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$preview/Contents/Info.plist")" == com.laszlo-farkas.appanatomy.downloadpreview ]]
lipo "$app/Contents/MacOS/App Anatomy" -verify_arch arm64
lipo "$app/Contents/MacOS/App Anatomy" -verify_arch x86_64
lipo "$helper" -verify_arch arm64
lipo "$helper" -verify_arch x86_64
lipo "$mcp" -verify_arch arm64
lipo "$mcp" -verify_arch x86_64
lipo "$preview_binary" -verify_arch arm64
lipo "$preview_binary" -verify_arch x86_64
# Sign every nested executable before the containing app.
codesign --force --keychain "$NOTARY_KEYCHAIN" --sign "$SIGNING_IDENTITY" --options runtime --timestamp --entitlements "$preview_entitlements" "$preview"
codesign --verify --strict "$preview"
codesign -d --entitlements :- "$preview" > "$base/preview-entitlements.plist" 2>/dev/null
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$base/preview-entitlements.plist")" == true ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.files.user-selected.read-only' "$base/preview-entitlements.plist")" == true ]]
! /usr/libexec/PlistBuddy -c 'Print :com.apple.security.network.client' "$base/preview-entitlements.plist" >/dev/null 2>&1
codesign --force --keychain "$NOTARY_KEYCHAIN" --sign "$SIGNING_IDENTITY" --options runtime --timestamp "$helper"
codesign --force --keychain "$NOTARY_KEYCHAIN" --sign "$SIGNING_IDENTITY" --options runtime --timestamp "$mcp"
codesign --verify --strict "$mcp"
codesign --force --keychain "$NOTARY_KEYCHAIN" --sign "$SIGNING_IDENTITY" --options runtime --timestamp "$app"
codesign --verify --deep --strict "$app"
python3 scripts/app-intents-smoke.py "$app"
/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)' python3 scripts/mcp-smoke.py "$mcp" "$app" --version "$version"
ditto -c -k --keepParent "$app" "$base/notary.zip"
xcrun notarytool submit "$base/notary.zip" --keychain-profile "$NOTARY_PROFILE" --keychain "$NOTARY_KEYCHAIN" --wait --timeout 30m --output-format json > "$base/result.json"
[[ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["status"])' "$base/result.json")" == Accepted ]]
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"
cp LICENSE "$stage/LICENSE"
name="App-Anatomy-$version-Universal.zip"
ditto -c -k --sequesterRsrc "$stage" "dist/release/$name"
(cd dist/release && shasum -a 256 "$name" > "$name.sha256")

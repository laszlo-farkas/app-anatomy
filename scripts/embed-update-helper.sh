#!/bin/bash
set -euo pipefail
out="${TARGET_BUILD_DIR}/${CONTENTS_FOLDER_PATH}/Helpers"
mkdir -p "$out"
parts=()
for arch in $ARCHS; do
    part="${TARGET_TEMP_DIR}/AppAnatomyUpdater-$arch"
    /usr/bin/xcrun swiftc -swift-version 6 -parse-as-library \
        -sdk "$SDKROOT" -target "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" \
        -O "${SRCROOT}/UpdateHelper/main.swift" -o "$part"
    parts+=("$part")
done
/usr/bin/lipo -create "${parts[@]}" -output "$out/AppAnatomyUpdater"
# A locally built app can run the helper; a distribution build replaces this
# with a Developer ID signature and a secure timestamp before signing its app.
if [[ "${CODE_SIGNING_ALLOWED:-NO}" != NO && "${EXPANDED_CODE_SIGN_IDENTITY:-}" != "" ]]; then
    /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime "$out/AppAnatomyUpdater"
else
    /usr/bin/codesign --force --sign - --options runtime "$out/AppAnatomyUpdater"
fi

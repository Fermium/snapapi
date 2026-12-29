#!/bin/zsh
# Builds build/Cam to API.app, signed ad hoc unless SIGN_IDENTITY is set. The kit's package-release.sh calls it too.
set -euo pipefail
cd "${0:A:h}/.."

# Without --disable-keychain SwiftPM can stop to ask for a github.com password it doesn't need.
for product in CamToAPIApp camtoapi; do swift build --disable-keychain -c release --product "$product" >&2; done
bin="$(swift build --disable-keychain -c release --show-bin-path)"
app="build/Cam to API.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" "$app/Contents/Helpers"
cp "$bin/CamToAPIApp" "$app/Contents/MacOS/CamToAPI"
install_name_tool -add_rpath @executable_path/../Frameworks "$app/Contents/MacOS/CamToAPI"
# In Helpers, because "camtoapi" and "CamToAPI" are the same file on a case-insensitive disk.
cp "$bin/camtoapi" "$app/Contents/Helpers/camtoapi"
ditto "$bin/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp Resources/CamToAPI.sdef "$app/Contents/Resources/CamToAPI.sdef"
cp Resources/Info.plist "$app/Contents/Info.plist"
iconset="$(mktemp -d)/CamToAPI.iconset"
swiftc -O -o .build/make-icon Sources/CamToAPIApp/UI/AppIcon.swift scripts/icon/main.swift
.build/make-icon "$iconset" >&2
iconutil -c icns "$iconset" -o "$app/Contents/Resources/CamToAPI.icns"
# The accent colour, so the system's own controls match the app's.
xcrun actool Resources/Assets.xcassets --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
  --accent-color AccentColor --output-partial-info-plist "$(mktemp)" > /dev/null
cp LICENSE "$app/Contents/Resources/LICENSE"
cp .build/checkouts/libwebp-Xcode/libwebp/COPYING "$app/Contents/Resources/libwebp-LICENSE.txt"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app/Contents/Resources/Sparkle-LICENSE.txt"
"${KIT_SCRIPTS:-.build/checkouts/fermium-kit/scripts}/sign-app.sh" "$app" >&2
echo "$app"

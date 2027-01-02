#!/usr/bin/env bash
# Builds an UNSIGNED iPhone and iPad app (.ipa). It needs Xcode. A sideload tool signs it for your devices.
# SIMULATOR=1 builds the app for the iOS simulator instead (screenshots.sh uses it).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(jq -r .version app/src-tauri/tauri.conf.json)"
BUILD="${BUILD_NUMBER:-1}"
OUT="app-ios/dist"
APP="$OUT/Payload/BrainHub.app"
if [ "${SIMULATOR:-}" = 1 ]; then SDKNAME=iphonesimulator PLATFORM=iPhoneSimulator SUFFIX=-simulator
else SDKNAME=iphoneos PLATFORM=iPhoneOS SUFFIX=; fi
SDK="$(xcrun --sdk "$SDKNAME" --show-sdk-path)"

rm -rf "$OUT"
mkdir -p "$APP"
. app-ios/core.sh
TRIPLE="arm64-apple-ios16.0$SUFFIX"
# The native terminal. SwiftTerm is MIT: its licence goes into the app.
app-ios/swiftterm.sh "$SDKNAME" "$TRIPLE"
TERM_LIB="app-ios/Vendor/SwiftTerm/$TRIPLE"
xcrun --sdk "$SDKNAME" swiftc -sdk "$SDK" -target "$TRIPLE" -O -parse-as-library -swift-version 5 \
  -I "$TERM_LIB" -L "$TERM_LIB" -lSwiftTerm \
  -module-name BrainHub -o "$APP/BrainHub" "${CORE[@]}" app-ios/Sources/*.swift
cp "$TERM_LIB/LICENSE" "$APP/SwiftTerm-LICENSE.txt"

# The app's text uses the same JetBrains Mono files as the hub's pages, with their licence.
cp hub/internal/web/static/fonts/JetBrainsMonoNerdFont-Regular.ttf hub/internal/web/static/fonts/JetBrainsMonoNerdFont-Bold.ttf \
  hub/internal/web/static/fonts/OFL.txt "$APP/"

for size in 120 152 167 180; do
  sips -z "$size" "$size" app/src-tauri/icons/icon.png --out "$APP/Icon$size.png" >/dev/null
done

cat >"$APP/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.llmbrain.hub.mobile</string>
  <key>CFBundleName</key><string>Brain Hub</string>
  <key>CFBundleDisplayName</key><string>Brain Hub</string>
  <key>CFBundleExecutable</key><string>BrainHub</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$PLATFORM</string></array>
  <key>DTPlatformName</key><string>$SDKNAME</string>
  <key>MinimumOSVersion</key><string>16.0</string>
  <key>LSRequiresIPhoneOS</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UISupportsIndirectInputEvents</key><true/>
  <key>UILaunchScreen</key><dict/>
  <!-- Without this, an iPhone draws an app at 60 Hz at most, also on a 120 Hz screen. -->
  <key>CADisableMinimumFrameDurationOnPhone</key><true/>
  <!-- Dark only, as the terminal is: a light screen cannot show the light text that agent CLIs print. -->
  <key>UIUserInterfaceStyle</key><string>Dark</string>
  <key>UIAppFonts</key><array>
    <string>JetBrainsMonoNerdFont-Regular.ttf</string><string>JetBrainsMonoNerdFont-Bold.ttf</string></array>
  <key>UISupportedInterfaceOrientations</key><array>
    <string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationLandscapeLeft</string>
    <string>UIInterfaceOrientationLandscapeRight</string></array>
  <key>UISupportedInterfaceOrientations~ipad</key><array>
    <string>UIInterfaceOrientationPortrait</string><string>UIInterfaceOrientationPortraitUpsideDown</string>
    <string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
  <key>CFBundleIcons</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key>
    <array><string>Icon120</string><string>Icon180</string></array></dict></dict>
  <key>CFBundleIcons~ipad</key><dict><key>CFBundlePrimaryIcon</key><dict><key>CFBundleIconFiles</key>
    <array><string>Icon152</string><string>Icon167</string></array></dict></dict>
  <!-- The pages and the address check use http:// on the tailnet, the same as the Mac app. HubURL refuses every
       host outside loopback and the tailnet. The narrower keys would cancel this one. -->
  <key>NSAppTransportSecurity</key><dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
  <key>NSLocalNetworkUsageDescription</key><string>Brain Hub connects to your Mac on your home network when Tailscale does not.</string>
  <!-- A file field on a hub page can open the camera. iOS stops the app without these texts. -->
  <key>NSCameraUsageDescription</key><string>Take a photo to send to your hub.</string>
  <key>NSMicrophoneUsageDescription</key><string>Record a video to send to your hub.</string>
</dict></plist>
PLIST
plutil -lint "$APP/Info.plist"

(cd "$OUT" && zip -qry "BrainHub-ios-$VERSION-unsigned.ipa" Payload)
ls -l "$OUT"/*.ipa

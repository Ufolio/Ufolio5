#!/bin/bash
# A quick look at a change: builds "Ufolio Preview.app" and opens it in the background.
#
#   ./scripts/preview.sh
#
# Unoptimised and compiled in parallel, so it's ready in a fraction of a full build's time (pages
# may scroll a little less smoothly than in a real build). It's its own app, with its own settings,
# data and Sync, so it never touches your real Ufolio. Never for releases: build-app.sh makes those.
set -euo pipefail
cd "$(dirname "$0")/.."

BUILD="build"
APP="$BUILD/Ufolio Preview.app"
SDK="$(xcrun --show-sdk-path)"
VERSION="$(cat VERSION)"
mkdir -p "$BUILD"

echo "→ Building Ufolio Preview"
swiftc -Onone -j "$(sysctl -n hw.ncpu)" -parse-as-library -sdk "$SDK" -target "$(uname -m)-apple-macos15.0" -D UFOLIO_TESTS \
  $(find Sources -name "*.swift") -o "$BUILD/Hush-preview"

# The one already open closes first, so the new build is what opens.
pkill -f "$APP/Contents/MacOS/Hush" 2>/dev/null && sleep 1 || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$BUILD/Hush-preview" "$APP/Contents/MacOS/Hush"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/${VERSION%%-*}/g" \
    -e "s/<string>com.danxharvard.hushbrowser<\/string>/<string>com.danxharvard.hushbrowser.preview<\/string>/" \
    -e "s/<string>Ufolio Browser<\/string>/<string>Ufolio Preview<\/string>/g" \
    Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp rules/youtube-ads.js rules/youtube-shield.js rules/forcefield.json Resources/Wallpaper.svg "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --deep --sign - "$APP"

open -g "$APP"
echo "✓ $APP (open in the background)"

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
# Spaces and line endings taken out, as build-app.sh reads it (a stray CR went into the copy's version).
VERSION="$(tr -d '[:space:]' < VERSION)"
mkdir -p "$BUILD"

echo "→ Building Ufolio Preview"
# Read into a list: a file name with a space no longer breaks the build, and the order is fixed.
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name "*.swift" | sort)
swiftc -Onone -j "$(sysctl -n hw.ncpu)" -parse-as-library -sdk "$SDK" -target "$(uname -m)-apple-macos15.0" -D UFOLIO_TESTS \
  "${SOURCES[@]}" -o "$BUILD/Hush-preview"

# The one already open closes first, so the new build is what opens.
# Matched as plain text (pkill -f read the path as a pattern), and only this checkout's copy.
PIDS="$(pgrep -lf "MacOS/Hush" | grep -F "$(pwd -P)/$APP/Contents/MacOS/Hush" | cut -d' ' -f1 || true)"
if [ -n "$PIDS" ]; then kill $PIDS 2>/dev/null || true; sleep 1; fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$BUILD/Hush-preview" "$APP/Contents/MacOS/Hush"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/${VERSION%%-*}/g" Resources/Info.plist > "$APP/Contents/Info.plist"
# Set by key, not by matching text: a reformatted Info.plist would have left the preview with the real Ufolio's ID and data.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.preview" \
  -c "Set :CFBundleName Ufolio Preview" -c "Set :CFBundleDisplayName Ufolio Preview" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp rules/youtube-ads.js rules/youtube-shield.js rules/forcefield.json "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# Signed as the release is (hardened runtime and its entitlements), so Contacts, camera and the Vault behave the same.
codesign --force --deep --options runtime --entitlements Resources/Ufolio.entitlements --sign - "$APP"

open -g "$APP"
echo "✓ $APP (open in the background)"

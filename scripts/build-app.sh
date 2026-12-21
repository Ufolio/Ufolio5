#!/bin/bash
# Builds "Ufolio Browser.app" (Intel + Apple Silicon) and a drag-to-install DMG.
#
#   ./scripts/build-app.sh            → build/Ufolio Browser.app, UfolioBrowser-<version>.zip and HushBrowser-<version>.zip (the same update file; the old name keeps copies from before the rename updating) and UfolioBrowser-<version>.dmg
#   ./scripts/build-app.sh --no-dmg   → just the app
#   ./scripts/build-app.sh --quick    → just the app, for this Mac's own processor only (about twice
#                                       as fast; for local testing only, never for releases)
#
# Works with Apple's Command Line Tools; Xcode is not required.
set -euo pipefail
cd "$(dirname "$0")/.."

# Spaces and line endings taken out, as release-local.sh reads it: a stray space or CR named the files differently.
VERSION="$(tr -d '[:space:]' < VERSION)"
APP_NAME="Ufolio Browser"
BUILD="build"
APP="$BUILD/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"

echo "→ Building Ufolio Browser $VERSION"
mkdir -p "$BUILD"

# Test hooks (benchmarks, the stress and leak tests, the smoothness meter) are only built in when
# asked for, in a quick build: UFOLIO_TESTS=1 ./scripts/build-app.sh --quick. The app people download carries none of them.
TEST_FLAGS=()
if [ -n "${UFOLIO_TESTS:-}" ]; then TEST_FLAGS=(-D UFOLIO_TESTS); echo "  with test hooks"; fi

# --quick: only this Mac's processor (a test copy for this Mac). Releases always build both.
ARCHS="x86_64 arm64"
QUICK=""
if [ "${1:-}" = "--quick" ]; then ARCHS="$(uname -m)"; QUICK=1; echo "  quick build: $ARCHS only (local testing)"; fi
# Test hooks only ever go in a quick build: an exported UFOLIO_TESTS put them in release-local.sh's update zip.
if [ -n "${UFOLIO_TESTS:-}" ] && [ -z "$QUICK" ]; then
  echo "✗ UFOLIO_TESTS is set: test hooks are only for --quick builds, never for an app people download." >&2; exit 1
fi

# This version's update files and installer go first: a build that stopped part-way left an earlier build's
# behind, and release-local.sh --no-build would sign and publish them. Only a full build makes them again.
rm -f "$BUILD/UfolioBrowser-$VERSION.zip" "$BUILD/UfolioBrowser-$VERSION.zip.sig" \
      "$BUILD/HushBrowser-$VERSION.zip" "$BUILD/HushBrowser-$VERSION.zip.sig" "$BUILD/UfolioBrowser-$VERSION.dmg"

# Read into a list: a file name with a space no longer breaks the build, and the order is fixed.
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name "*.swift" | sort)

for ARCH in $ARCHS; do
  echo "  compiling for $ARCH"
  # -dead_strip: code nothing calls is left out of the app.
  swiftc -O -parse-as-library -sdk "$SDK" -target "$ARCH-apple-macos15.0" ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} \
    -Xlinker -dead_strip "${SOURCES[@]}" -o "$BUILD/Hush-$ARCH"
done
if [ -n "$QUICK" ]; then cp "$BUILD/Hush-$ARCHS" "$BUILD/Hush"
else lipo -create "$BUILD/Hush-x86_64" "$BUILD/Hush-arm64" -output "$BUILD/Hush"; fi
# The app ships without its internal symbol names (about half its size). A copy with them is kept
# beside the build, so a crash log's addresses can still be named: atos -o build/Hush-symbols -l <loaded at> <address>
cp "$BUILD/Hush" "$BUILD/Hush-symbols"
strip -x "$BUILD/Hush"

# Only when missing: on a fresh checkout file dates are arbitrary, and a date check remade the tracked icon mid-release.
# After changing a master picture, delete Resources/AppIcon.icns so it is made again.
if [ ! -f Resources/AppIcon.icns ]; then
  # Made from the icon's masters: AppIcon-1024.png (from AppIcon.svg) and the small sizes.
  echo "  making app icon"
  rm -rf "$BUILD/AppIcon.iconset"; mkdir -p "$BUILD/AppIcon.iconset"
  for n in 16 32 128 256 512; do
    sips -z $n $n Resources/AppIcon-1024.png --out "$BUILD/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
    sips -z $((n*2)) $((n*2)) Resources/AppIcon-1024.png --out "$BUILD/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
  done
  # 16 and 32 pixels use the simpler small drawing (AppIcon-small.svg): the full one blurs that small.
  cp Resources/AppIcon-16.png "$BUILD/AppIcon.iconset/icon_16x16.png"
  cp Resources/AppIcon-32.png "$BUILD/AppIcon.iconset/icon_16x16@2x.png"
  cp Resources/AppIcon-32.png "$BUILD/AppIcon.iconset/icon_32x32.png"
  iconutil -c icns "$BUILD/AppIcon.iconset" -o Resources/AppIcon.icns
fi

echo "  assembling app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "$BUILD/Hush" "$APP/Contents/MacOS/Hush"
# A test build ("0.50.0-beta.1") gets a plain number as its build version, as macOS expects.
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/${VERSION%%-*}/g" Resources/Info.plist > "$APP/Contents/Info.plist"
# A quick build is a test copy: the test copies' own ID and name, so it never opens or migrates the real Ufolio's data.
if [ -n "$QUICK" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.tryforcefield" \
    -c "Set :CFBundleName Ufolio Force Field" -c "Set :CFBundleDisplayName Ufolio Force Field" "$APP/Contents/Info.plist"
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp rules/youtube-ads.js "$APP/Contents/Resources/youtube-ads.js"   # YouTube ad blocking (updates itself, signed)
cp rules/youtube-shield.js "$APP/Contents/Resources/youtube-shield.js"   # YouTube shield (stops ads being planned; updates itself, signed)
cp rules/forcefield.json "$APP/Contents/Resources/forcefield.json"   # Force Field rules pack (updates itself, signed)
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Free "ad-hoc" signature: needed for Apple Silicon Macs to open the app at all.
# The hardened runtime: nothing else can be loaded into Ufolio or attach to it (The Vault's key is in its memory).
codesign --force --deep --options runtime --entitlements Resources/Ufolio.entitlements --sign - "$APP"
# --strict, as the updater's rollback checks it; a release must hold both processors.
codesign --verify --deep --strict "$APP"
if [ -z "$QUICK" ]; then lipo "$APP/Contents/MacOS/Hush" -verify_arch x86_64 arm64; fi

# The zip is what installed copies download when they update themselves.
# (Never for a quick build: it runs on this Mac's kind of processor only.)
if [ -z "$QUICK" ]; then
  ZIP="$BUILD/UfolioBrowser-$VERSION.zip"
  OLD_ZIP="$BUILD/HushBrowser-$VERSION.zip"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
  # The same file under its old name: copies from before the rename only look for that one.
  # Identical bytes, so one signature covers both.
  cp "$ZIP" "$OLD_ZIP"
  echo "✓ $ZIP ($(du -h "$ZIP" | cut -f1)), also as $OLD_ZIP"
fi

if [ "${1:-}" != "--no-dmg" ] && [ -z "$QUICK" ]; then
  DMG="$BUILD/UfolioBrowser-$VERSION.dmg"
  bash scripts/make-installer.sh "$APP" "$DMG"
  echo "✓ $DMG ($(du -h "$DMG" | cut -f1))"
fi
echo "✓ $APP"

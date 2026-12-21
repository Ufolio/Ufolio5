#!/bin/bash
# A test copy for this Mac, fast: ./scripts/try.sh builds and opens build/try/Ufolio Force Field.app.
# It has its own bundle ID and name (as test-copy.sh's), so it never uses or migrates your real Ufolio's data.
#
# Only the files that changed since the last try are compiled again (the first try compiles them all), and without
# optimisation, so a small change is ready in well under a minute. It runs a little slower than a real build: for
# trying features and design, never for measuring speed, and never for releases (those use build-app.sh).
#
#   ./scripts/try.sh            → build and open
#   ./scripts/try.sh --no-open  → just build
#   UFOLIO_TESTS=1 ./scripts/try.sh → with the test switches (UFOLIO_SETUP_TEST=1 and the rest), as build-app.sh
#     takes them. The next try without it compiles everything once more, so no test switch is left in.
set -euo pipefail
cd "$(dirname "$0")/.."

# Spaces and line endings taken out, as build-app.sh reads it (a stray CR went into the copy's version).
VERSION="$(tr -d '[:space:]' < VERSION)"
TRY="build/try"
OBJ="$TRY/obj"
APP="$TRY/Ufolio Force Field.app"
# The copy from before it had its own ID (it shared the real Ufolio's settings, Vault and history).
rm -rf "$TRY/Ufolio Browser.app"
SDK="$(xcrun --show-sdk-path)"
mkdir -p "$OBJ"
# Its own temporary folder: the system one can be cleared or unreachable mid-build.
export TMPDIR="$PWD/$TRY/tmp/"
mkdir -p "$TMPDIR"

# Each source file's own compiled piece, kept between tries: the map tells swiftc where they are.
SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find Sources -name "*.swift" | sort)
MAP="$TRY/output-file-map.json"
{
  printf '{\n  "": { "swift-dependencies": "%s/master.swiftdeps" }' "$PWD/$OBJ"
  for f in "${SOURCES[@]}"; do
    name="$(echo "$f" | tr '/' '_' | sed 's/\.swift$//')"
    printf ',\n  "%s": { "object": "%s/%s.o", "swift-dependencies": "%s/%s.swiftdeps" }' \
      "$PWD/$f" "$PWD/$OBJ" "$name" "$PWD/$OBJ" "$name"
  done
  printf '\n}\n'
} > "$MAP.new"
# A file added or removed means a fresh map; otherwise the old one stays, so nothing looks changed.
if ! cmp -s "$MAP.new" "$MAP"; then mv "$MAP.new" "$MAP"; else rm "$MAP.new"; fi

ABS=()
for f in "${SOURCES[@]}"; do ABS+=("$PWD/$f"); done

echo "→ Trying Ufolio $VERSION (only what changed is compiled)"
TEST_FLAGS=()
if [ -n "${UFOLIO_TESTS:-}" ]; then TEST_FLAGS=(-D UFOLIO_TESTS); echo "  with test switches"; fi
# Switched on or off since the last try: everything is compiled again (an unchanged file kept its old answer).
SWITCHES="${UFOLIO_TESTS:+on}"
if [ "$(cat "$OBJ/test-switches" 2>/dev/null)" != "$SWITCHES" ]; then
  rm -f "$OBJ"/*.swiftdeps "$OBJ"/*.o
  printf '%s' "$SWITCHES" > "$OBJ/test-switches"
fi
START=$(date +%s)
swiftc -Onone -incremental -enable-batch-mode -j "$(sysctl -n hw.ncpu)" \
  -output-file-map "$MAP" -module-name Hush -parse-as-library \
  -sdk "$SDK" -target "$(uname -m)-apple-macos15.0" \
  ${TEST_FLAGS[@]+"${TEST_FLAGS[@]}"} "${ABS[@]}" -o "$TRY/Hush"
echo "  compiled in $(( $(date +%s) - START ))s"

# The bundle, as build-app.sh makes it (no zip, no installer, symbols kept for crash logs).
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$TRY/Hush" "$APP/Contents/MacOS/Hush"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD__/${VERSION%%-*}/g" Resources/Info.plist > "$APP/Contents/Info.plist"
# Its own ID: with the real one it shared the installed Ufolio's data, or handed itself over to it and quit.
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.tryforcefield" \
  -c "Set :CFBundleName Ufolio Force Field" -c "Set :CFBundleDisplayName Ufolio Force Field" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp rules/youtube-ads.js rules/youtube-shield.js rules/forcefield.json "$APP/Contents/Resources/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
codesign --force --deep --options runtime --entitlements Resources/Ufolio.entitlements --sign - "$APP"   # errors shown: a failed signing stopped the script silently
echo "✓ $APP"

if [ "${1:-}" != "--no-open" ]; then
  # A test copy still open would be handed the new one's window (a second Ufolio passes everything to the first
  # and quits): this checkout's copies with the same ID (this one and test-copy.sh's) are quit first. The Ufolio
  # in Applications is never touched. Paths are matched as plain text: pgrep -f read $PWD as a pattern.
  copies() {
    pgrep -lf "MacOS/Hush" | grep -F -e "$(pwd -P)/$APP/Contents/MacOS/Hush" -e "$(pwd -P)/build/Ufolio Test.app/Contents/MacOS/Hush" \
      | cut -d' ' -f1 || true
  }
  for pid in $(copies); do kill "$pid" 2>/dev/null || true; done
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -n "$(copies)" ] || break; sleep 0.5; done
  open -n "$APP"
fi

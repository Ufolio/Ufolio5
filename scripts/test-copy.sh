#!/bin/bash
# Makes "build/Ufolio Test.app": the quick build under its own bundle ID, so it never touches
# the installed Ufolio's data or gets confused with it, then opens it in the background.
# (The test copies' ID and name: try.sh's copy uses the same ones.)
set -euo pipefail
cd "$(dirname "$0")/.."
ID="com.danxharvard.hushbrowser.tryforcefield"
UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null
rm -rf "build/Ufolio Test.app"
cp -R "build/Ufolio Browser.app" "build/Ufolio Test.app"
P="build/Ufolio Test.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $ID" "$P"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Ufolio Force Field" "$P"
# The display name too: without it the Dock, menu bar and notifications said "Ufolio Browser".
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Ufolio Force Field" "$P"
# Signed as the release is (hardened runtime and its entitlements), so Contacts, camera and the Vault behave the same.
codesign --force --deep --options runtime --entitlements Resources/Ufolio.entitlements --sign - "build/Ufolio Test.app"
# A copy already open is asked to quit (never killed: it saves its tabs and settings first).
# try.sh's copy has the same ID, so it would be handed this one's windows: it is asked too.
running() { pgrep -f "Ufolio (Test|Force Field)\.app/Contents/MacOS/Hush" >/dev/null; }
# Asked again each second: with both open, one quit reaches only one of them.
for _ in $(seq 1 30); do
  running || break
  osascript -e "tell application id \"$ID\" to quit" 2>/dev/null || true
  sleep 1
done
open -g "build/Ufolio Test.app" --args "$@"
echo "opened build/Ufolio Test.app"

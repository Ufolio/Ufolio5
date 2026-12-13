#!/bin/bash
# Makes "build/Ufolio Test.app": the quick build under its own bundle ID, so it never touches
# the installed Ufolio's data or gets confused with it, then opens it in the background.
set -euo pipefail
cd "$(dirname "$0")/.."
UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null
rm -rf "build/Ufolio Test.app"
cp -R "build/Ufolio Browser.app" "build/Ufolio Test.app"
P="build/Ufolio Test.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.v5test" "$P"
/usr/libexec/PlistBuddy -c "Set :CFBundleName Ufolio Test" "$P"
codesign --force --deep --sign - "build/Ufolio Test.app" 2>/dev/null
# A copy already open is asked to quit (never killed: it saves its tabs and settings first).
if pgrep -f "Ufolio Test.app/Contents/MacOS/Hush" >/dev/null; then
  osascript -e 'tell application id "com.danxharvard.hushbrowser.v5test" to quit' 2>/dev/null || true
  for _ in $(seq 1 30); do pgrep -f "Ufolio Test.app/Contents/MacOS/Hush" >/dev/null || break; sleep 1; done
fi
open -g "build/Ufolio Test.app" --args "$@"
echo "opened build/Ufolio Test.app"

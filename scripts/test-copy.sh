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
pkill -f "Ufolio Test.app/Contents/MacOS/Hush" 2>/dev/null || true
open -g "build/Ufolio Test.app" --args "$@"
echo "opened build/Ufolio Test.app"

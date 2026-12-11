#!/bin/bash
# Measures how smoothly Ufolio scrolls: WindowServer, WebKit and Ufolio CPU while a page scrolls
# for 20 seconds in a visible window. Appends the result to docs/perf/log.md.
#   scripts/measure-scroll.sh [url]      (builds a test copy first)
# The window comes to the front for about 25 seconds: hidden windows aren't painted, so a
# background run would measure nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
URL="${1:-https://en.wikipedia.org/wiki/Mars}"
UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null
APP="build/Ufolio Measure.app"
rm -rf "$APP"; cp -R "build/Ufolio Browser.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.v5measure" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>/dev/null
open -n "$APP" --args --measure-scroll "$URL"
sleep 5   # page loaded and scrolling
SAMPLES=$(top -l 21 -s 1 -stats pid,command,cpu | awk '
  /^Processes:/ { n++ }
  n > 1 && $2 == "WindowServer" { ws += $3 }
  n > 1 && $2 ~ /WebContent/ { wc += $NF }
  n > 1 && $2 == "Hush" { hush += $3 }
  END { s = n - 1; printf "%.1f %.1f %.1f", ws / s, wc / s, hush / s }')
read -r WS WC HUSH <<< "$SAMPLES"
LINE="$(date '+%Y-%m-%d %H:%M') | $(git rev-parse --short HEAD) | WindowServer ${WS}% | WebContent ${WC}% | Ufolio ${HUSH}% | $URL"
echo "$LINE"
[ -f docs/perf/log.md ] || printf '# Scroll measurements\n\nOn the 2017 iMac (i5-7600K, Radeon Pro 580). Reference: Safari about 28%% WindowServer, Ufolio2 about 39%%.\nWebContent includes every app'"'"'s web pages, so close Safari first.\n\n' > docs/perf/log.md
echo "- $LINE" >> docs/perf/log.md

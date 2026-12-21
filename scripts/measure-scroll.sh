#!/bin/bash
# Measures how smoothly Ufolio scrolls. A visible 1200 × 800 window scrolls a page for 20 seconds with trackpad scroll
# events (WebKit scrolls it off the page's main thread, as under your fingers) while the page counts its own frames.
# Records frames drawn and missed, the worst frame, and WindowServer, WebKit and Ufolio CPU, in docs/perf/log.md.
#   scripts/measure-scroll.sh [url]                    (builds a test copy first; SKIP_BUILD=1 to reuse the last)
#   VARIANT=nocorner scripts/measure-scroll.sh         the page without its rounded card
#   VARIANT=nofrost scripts/measure-scroll.sh          the window without its frosted backdrop
#   VARIANT=nosubpixel / nosmooth                      without subpixel text in page layers / the text smoothing style
# The window comes to the front for about 30 seconds: hidden windows aren't painted, so a background run would
# measure nothing. Close Safari first: WebKit counts every app's web pages.
set -euo pipefail
cd "$(dirname "$0")/.."
URL="${1:-https://en.wikipedia.org/wiki/Mars}"
VARIANT="${VARIANT:-}"
[ -n "${SKIP_BUILD:-}" ] || UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null
APP="build/Ufolio Measure.app"
rm -rf "$APP"; cp -R "build/Ufolio Browser.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.v5measure" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>/dev/null
OUT="$PWD/build/scroll-result.txt"; rm -f "$OUT"
# Started directly (not with open, which didn't pass the arguments through to a fresh copy).
UFOLIO_SCROLL_VARIANT="$VARIANT" "$APP/Contents/MacOS/Hush" --measure-scroll "$URL" "$OUT" >/dev/null 2>&1 &
PID=$!
# Stopped at the end if it hasn't quit by itself (it was left running).
trap 'kill "$PID" 2>/dev/null || true' EXIT
sleep 6   # page loaded and scrolling
SAMPLES=$(top -l 19 -s 1 -stats pid,command,cpu | awk '
  /^Processes:/ { n++ }
  n > 1 && $2 == "WindowServer" { ws += $3 }
  n > 1 && $2 ~ /^com.apple.WebKi/ { wc += $NF }   # every WebKit process: pages, GPU, network
  n > 1 && $2 == "Hush" { hush += $3 }
  END { s = n - 1; if (s < 1) s = 1; printf "%.1f %.1f %.1f", ws / s, wc / s, hush / s }')
read -r WS WC HUSH <<< "$SAMPLES"
for _ in $(seq 30); do [ -f "$OUT" ] && break; sleep 1; done
FRAMES=0; MISSED=0; WORST=0
[ -f "$OUT" ] && read -r FRAMES MISSED WORST < "$OUT" || true   # the result has no newline, so read "fails" having read it
DROP=$(awk -v f="$FRAMES" -v m="$MISSED" 'BEGIN { printf "%.1f", (f + m) ? 100 * m / (f + m) : 0 }')
LINE="$(date '+%Y-%m-%d %H:%M') | $(git rev-parse --short HEAD)${VARIANT:+ ($VARIANT)} | missed ${DROP}% ($MISSED of $((FRAMES + MISSED))), worst ${WORST} ms | WindowServer ${WS}% | WebKit ${WC}% | Ufolio ${HUSH}% | $URL"
echo "$LINE"
mkdir -p docs/perf
[ -f docs/perf/log.md ] || printf '# Scroll measurements\n\nOn the 2017 iMac (i5-7600K, Radeon Pro 580). Reference: Safari about 28%% WindowServer, Ufolio2 about 39%%.\nWebContent includes every app'"'"'s web pages, so close Safari first.\n\n' > docs/perf/log.md
echo "- $LINE" >> docs/perf/log.md

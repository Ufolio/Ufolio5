#!/bin/bash
# Measures how smoothly Ufolio's windows move: resizing, switching tabs, the sidebar sliding,
# and windows opening and closing, counting the frames that came late (hitches).
#   scripts/measure-glide.sh [url]      (builds a test copy first)
# The window comes to the front for about 40 seconds: hidden windows aren't painted, so a
# background run would measure nothing. Appends the result to docs/perf/glide.md.
set -euo pipefail
cd "$(dirname "$0")/.."
URL="${1:-https://en.wikipedia.org/wiki/Mars}"
if [ -z "${SKIP_BUILD:-}" ]; then UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null; fi
APP="build/Ufolio Measure.app"
rm -rf "$APP"; cp -R "build/Ufolio Browser.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.v5measure" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>/dev/null
OUT="$(mktemp -t ufolio-glide)"
open -W -n "$APP" --args --measure-glide "$URL" "$OUT"
RESULT="$(cat "$OUT")"; rm -f "$OUT"
echo "$RESULT"
mkdir -p docs/perf
[ -f docs/perf/glide.md ] || printf '# Glide measurements\n\nHitches: frames shown more than half a frame late while the window resizes, tabs switch, the sidebar slides and windows open.\n\n' > docs/perf/glide.md
{ echo "## $(date '+%Y-%m-%d %H:%M') · $(git rev-parse --short HEAD)$(git diff --quiet || echo '+changes') · $URL"; echo '```'; echo "$RESULT"; echo '```'; echo; } >> docs/perf/glide.md

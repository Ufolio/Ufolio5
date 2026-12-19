#!/bin/bash
# Stress test of Ufolio itself: 100 tabs opened, switched through and closed, the sidebar and a resize with 100 tabs,
# 10 windows. A copy of its own (its own settings and files) comes to the front for about 90 seconds.
#   scripts/stress-app.sh            (builds a test copy first; SKIP_BUILD=1 to reuse the last)
# Appends the result to docs/perf/stress.md. scripts/stress-core.sh does history, bookmarks and filter lists.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${SKIP_BUILD:-}" ] || UFOLIO_TESTS=1 ./scripts/build-app.sh --quick >/dev/null
APP="build/Ufolio Measure.app"
rm -rf "$APP"; cp -R "build/Ufolio Browser.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.v5measure" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP" 2>/dev/null
# HOLD=1: debuggable, so `leaks <pid>` can read its memory while it waits.
if [ -n "${HOLD:-}" ]; then
  printf '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>' > build/debuggable.plist
  codesign --force --sign - --entitlements build/debuggable.plist "$APP" 2>/dev/null
fi
defaults write com.danxharvard.hushbrowser.v5measure hasOnboarded -bool true   # no setup guide in the way
OUT="$(mktemp -t ufolio-stress)"
SAMPLES="$PWD/build/stress-samples"; rm -rf "$SAMPLES"; mkdir -p "$SAMPLES"   # with SAMPLE=1, where the time goes
[ -z "${SAMPLE:-}" ] || export UFOLIO_STRESS_SAMPLE="$SAMPLES"
open -W -n --env UFOLIO_STRESS_SAMPLE="${UFOLIO_STRESS_SAMPLE:-}" --env UFOLIO_STRESS_HOLD="${HOLD:-}" "$APP" --args --stress "$PWD/scripts/speed-guard-urls.txt" "$OUT"
RESULT="$(cat "$OUT")"; rm -f "$OUT"
echo "$RESULT"
mkdir -p docs/perf
[ -f docs/perf/stress.md ] || printf '# Stress tests\n\nSteps: how long the main thread was held by each (the worst is what you feel). Frames missed meanwhile.\n\n' > docs/perf/stress.md
{ echo "## $(date '+%Y-%m-%d %H:%M') · $(git rev-parse --short HEAD)$(git diff --quiet || echo '+changes')"; echo '```'; echo "$RESULT"; echo '```'; echo; } >> docs/perf/stress.md

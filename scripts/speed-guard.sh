#!/bin/bash
# Speed guard: compares this checkout against a known-fast build (default v0.61.0-beta.7) before
# a release, so new work can't quietly slow browsing or Head Start.
#
#   ./scripts/speed-guard.sh [base-tag] [rounds]
#
# Builds a test copy of each, then loads the sites in scripts/speed-guard-urls.txt with each copy
# in turn (alternating, so the network affects both alike): once plainly and once as Head Start
# would (the page loaded ahead while the pointer rests on its link). Prints the median times and
# exits 1 if this checkout is clearly slower (over 25% and 60 ms more on any measure).
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="${1:-v0.61.0-beta.7}"; ROUNDS="${2:-3}"
OUT="${TMPDIR:-/tmp}/ufolio-speed-guard"; rm -rf "$OUT"; mkdir -p "$OUT"
URLS="$PWD/scripts/speed-guard-urls.txt"

make_copy() {   # make_copy <source folder> <name>
  ( cd "$1" && UFOLIO_TESTS=1 bash scripts/build-app.sh --quick >"$OUT/build-$2.log" 2>&1 ) || { tail -20 "$OUT/build-$2.log"; exit 1; }
  local A="$OUT/$2/Ufolio Perf.app"; mkdir -p "$OUT/$2"
  cp -R "$1/build/Ufolio Browser.app" "$A"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.perftest" -c "Set :CFBundleDisplayName Ufolio Perf" "$A/Contents/Info.plist"
  codesign --force --deep --sign - "$A" 2>/dev/null
}

echo "→ Building $BASE"
git worktree remove --force "$OUT/src" 2>/dev/null || true
# Removed however the script ends: a failed base build left the worktree behind.
trap 'git worktree remove --force "$OUT/src" 2>/dev/null || true' EXIT
# git's errors are shown: a failure here used to stop the script with no message.
git worktree add -q --detach "$OUT/src" "$BASE"
make_copy "$OUT/src" base
git worktree remove --force "$OUT/src"
echo "→ Building this checkout"
make_copy "$PWD" head

# Setup done for the copies (they share one settings domain): Ufolio 5 opens its setup guide first otherwise, and the
# benchmark only starts in a browser window, so it waited on the guide until it was killed and measured nothing.
defaults write com.danxharvard.hushbrowser.perftest hasOnboarded -bool true

run() {   # run <name> <mode> <n>
  pgrep -f "Ufolio Perf.app" | xargs kill -9 2>/dev/null || true; sleep 1
  local F="$OUT/$1-$2-$3.csv"
  if [ "$2" = headstart ]; then
    UFOLIO_BENCH="$URLS" UFOLIO_BENCH_OUT="$F" UFOLIO_BENCH_PRELOAD=1 "$OUT/$1/Ufolio Perf.app/Contents/MacOS/Hush" >/dev/null 2>&1 &
  else
    UFOLIO_BENCH="$URLS" UFOLIO_BENCH_OUT="$F" "$OUT/$1/Ufolio Perf.app/Contents/MacOS/Hush" >/dev/null 2>&1 &
  fi
  # Ufolio 5's benchmark visits every site both ways in one run (4 rounds), so it gets longer.
  local P=$!; for _ in $(seq 1 600); do kill -0 $P 2>/dev/null || break; sleep 1; done
  kill -9 $P 2>/dev/null || true
}

for n in $(seq 1 "$ROUNDS"); do
  for mode in plain headstart; do
    echo "→ Round $n, $mode"
    run base $mode $n
    # Ufolio 5 times plain and Head Start visits in the same run: once a round is enough.
    if [ "$mode" = plain ]; then run head $mode $n; fi
  done
done

python3 - "$OUT" <<'PY'
# Two formats. The base (0.61): round,url,commit_ms,finish_ms,fcp_ms,… with round "first" or "return", one file per
# mode. Ufolio 5: mode,url,round,paint_ms,loaded_ms, both modes in each file, round 1–3 after a warm-up (so return
# visits). Compared like with like: return visits, first paint and finished, plain and Head Start.
import csv, glob, os, statistics, sys
out = sys.argv[1]; bad = []
def values(name, mode, what):
    v = []
    for f in glob.glob(os.path.join(out, f"{name}-*.csv")):
        rows = list(csv.reader(open(f)))
        if not rows: continue
        if rows[0][:1] == ["mode"]:                       # Ufolio 5
            for r in rows[1:]:
                if len(r) >= 5 and r[0] == mode: v.append(int(r[3] if what == "paint" else r[4]))
        elif f"-{mode}-" in os.path.basename(f):          # the base, one mode per file
            for r in rows[1:]:
                if len(r) > 4 and r[0] == "return":
                    x = r[4] if what == "paint" else r[3]
                    if x.lstrip('-').isdigit() and int(x) >= 0: v.append(int(x))
    return v
print(f"{'measure (median ms)':34} {'base':>7} {'this':>7}")
compared = 0
for mode in ("plain", "headstart"):
    for what, label in (("paint", "first paint"), ("loaded", "finished")):
        b, h = values("base", mode, what), values("head", mode, what)
        if not b or not h:
            print(f"{mode+' '+label:34} {'—' if not b else int(statistics.median(b)):>7} {'—' if not h else int(statistics.median(h)):>7}  ← no numbers")
            bad.append(f"{mode} {label} (not measured)"); continue
        b, h = int(statistics.median(b)), int(statistics.median(h)); compared += 1
        flag = h > b * 1.25 and h - b > 60
        if flag: bad.append(f"{mode} {label}")
        print(f"{mode+' '+label:34} {b:7} {h:7}{'  ← slower' if flag else ''}")
# Nothing compared is a failure, never "OK": it passed for months measuring nothing.
print("\nSLOWER OR NOT MEASURED: " + ", ".join(bad) if bad else f"\nOK: no slower than the base ({compared} measures)")
sys.exit(1 if bad else 0)
PY

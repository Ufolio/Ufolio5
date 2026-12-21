#!/bin/bash
# Signs a YouTube script in rules/ so installed copies of Ufolio will use it (they refuse it otherwise).
# Bump the "Version:" number on its first line first: Ufolio only takes a newer copy.
#   ./scripts/sign-youtube-ads.sh                 → rules/youtube-ads.js.sig
#   ./scripts/sign-youtube-ads.sh youtube-shield  → rules/youtube-shield.js.sig
set -euo pipefail
cd "$(dirname "$0")/.."
NAME="${1:-youtube-ads}"
# Only the two scripts: a typo or a ../ path signed the wrong file.
case "$NAME" in
  youtube-ads|youtube-shield) ;;
  *) echo "Unknown script: $NAME (youtube-ads or youtube-shield)" >&2; exit 2 ;;
esac
TMP="$(mktemp)"; SIG="$(mktemp)"
trap 'rm -f "$TMP" "$SIG"' EXIT
printf 'ufolio-%s\n' "$NAME" > "$TMP"
cat "rules/$NAME.js" >> "$TMP"
# Signed into a temporary file first: a missing or bad key used to leave an empty .sig in place of the good one.
HUSH_UPDATE_KEY="$(cat ~/.hush-update-signing-key)" swift scripts/sign-update.swift "$TMP" > "$SIG"
[ -s "$SIG" ] || { echo "Signing produced an empty signature; rules/$NAME.js.sig is unchanged" >&2; exit 1; }
chmod 644 "$SIG"; mv "$SIG" "rules/$NAME.js.sig"
echo "Signed rules/$NAME.js (version $(grep -o 'Version: [0-9]*' "rules/$NAME.js" | head -1 | cut -d' ' -f2))"

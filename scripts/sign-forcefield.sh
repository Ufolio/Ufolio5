#!/bin/bash
# Signs Force Field's rules pack (rules/forcefield.json) so installed copies of Ufolio will use it
# (they refuse it otherwise). Raise its "version" first: Ufolio only takes a newer pack.
# Then push to main; the YouTube test run publishes it to the rules-live branch if it passes.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -I -c 'import json,sys; json.load(open("rules/forcefield.json"))' || { echo "rules/forcefield.json isn't valid JSON" >&2; exit 1; }
TMP="$(mktemp)"; SIG="$(mktemp)"
trap 'rm -f "$TMP" "$SIG"' EXIT
printf 'ufolio-forcefield\n' > "$TMP"
cat rules/forcefield.json >> "$TMP"
# Signed into a temporary file first: a missing or bad key used to leave an empty .sig in place of the good one.
HUSH_UPDATE_KEY="$(cat ~/.hush-update-signing-key)" swift scripts/sign-update.swift "$TMP" > "$SIG"
[ -s "$SIG" ] || { echo "Signing produced an empty signature; rules/forcefield.json.sig is unchanged" >&2; exit 1; }
chmod 644 "$SIG"; mv "$SIG" rules/forcefield.json.sig
echo "Signed rules/forcefield.json (version $(python3 -I -c 'import json; print(json.load(open("rules/forcefield.json"))["version"])'))"

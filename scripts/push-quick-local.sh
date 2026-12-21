#!/bin/bash
# Publishes live/live.json (PushQuick) from this Mac, for when GitHub's PushQuick run can't get a macOS machine.
# The same steps as .github/workflows/live.yml: check the pack, sign it with the update key, check the signature,
# and put it on the live-pack branch, where every copy of Ufolio fetches it.
#
#   scripts/push-quick-local.sh          checks and signs, and shows what would be published
#   scripts/push-quick-local.sh --push   ...and publishes it
#
# Needs the update signing key in ~/.hush-update-signing-key (the same key as the HUSH_UPDATE_KEY secret).
# The key is read straight into the signer and never printed.
set -euo pipefail
cd "$(dirname "$0")/.."

KEY_FILE="$HOME/.hush-update-signing-key"
[ -f "$KEY_FILE" ] || { echo "No signing key at $KEY_FILE." >&2; exit 1; }

WORK="$(mktemp -d)"
# Set before published.json is written: a failed fetch left it in the repo, and release-local.sh then refused.
# Its full path: after --push the script is in $WORK/out, where a plain "published.json" missed the repo's copy.
PUBLISHED="$PWD/published.json"
trap 'rm -rf "$WORK" "$PUBLISHED"' EXIT

# The published pack, from git (raw.githubusercontent.com is cached for minutes).
# Only "no such branch" (2) means nothing is published yet: a network failure was taken as version 0.
LS=0; git ls-remote --exit-code --heads origin live-pack >/dev/null || LS=$?
if [ "$LS" = 0 ]; then
  git fetch -q --depth 1 origin live-pack
  git show FETCH_HEAD:live.json > published.json
elif [ "$LS" = 2 ]; then
  echo '{"version": 0}' > published.json
else
  echo "Couldn't reach GitHub to read the published pack." >&2; exit 1
fi
python3 -I scripts/check-live-pack.py

mkdir -p "$WORK/out"
cp live/live.json "$WORK/out/live.json"
{ printf 'ufolio-live\n'; cat "$WORK/out/live.json"; } > "$WORK/signed-input"
HUSH_UPDATE_KEY="$(tr -d '[:space:]' < "$KEY_FILE")" swift scripts/sign-update.swift "$WORK/signed-input" > "$WORK/out/live.json.sig"
swift tests/youtube/verify-signatures.swift --live "$WORK/out/live.json"

VERSION="$(python3 -I -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$WORK/out/live.json")"
if [ "${1:-}" != "--push" ]; then
  echo "Pack $VERSION is checked and signed. Run again with --push to publish it."
  exit 0
fi

cd "$WORK/out"
git init -q -b live-pack
git add live.json live.json.sig
git commit -qm "Live pack $VERSION"
git push -q --force "$(git -C "$OLDPWD" remote get-url origin)" live-pack
echo "Published pack $VERSION. Copies of Ufolio take it within 4 hours, or a couple of minutes after they next open."

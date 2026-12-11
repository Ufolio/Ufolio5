#!/bin/bash
# Opens 250 tabs in the test copy (made by scripts/test-copy.sh), for checking Ufolio with lots of tabs.
set -euo pipefail
cd "$(dirname "$0")/.."
URLS=()
while [ ${#URLS[@]} -lt 250 ]; do
  while IFS= read -r u; do [ -n "$u" ] && [ ${#URLS[@]} -lt 250 ] && URLS+=("$u"); done < scripts/speed-guard-urls.txt
done
open -g -a "$PWD/build/Ufolio Test.app" "${URLS[@]}"
echo "opened ${#URLS[@]} tabs"

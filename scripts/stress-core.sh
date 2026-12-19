#!/bin/bash
# Stress test of the parts with no window (history, bookmarks, suggestions, filter lists), built optimised as Ufolio is.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <({ find Sources/Core Sources/Blocker -name '*.swift'; echo stress/main.swift; } | sort)
swiftc -O -sdk "$(xcrun --show-sdk-path)" -target "$(uname -m)-apple-macos15.0" -swift-version 5 "${FILES[@]}" -o build/stress-core
build/stress-core

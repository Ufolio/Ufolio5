#!/bin/bash
# Compiles the code that has no window (Sources/Core) with the tests and runs them.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
SDK="$(xcrun --show-sdk-path)"
FILES=()
while IFS= read -r f; do FILES+=("$f"); done < <({ find Sources/Core Sources/Blocker -name '*.swift'; find tests -maxdepth 1 -name '*.swift'; } | sort)
swiftc -sdk "$SDK" -target "$(uname -m)-apple-macos15.0" -swift-version 5 "${FILES[@]}" -o build/tests
build/tests

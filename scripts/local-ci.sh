#!/bin/bash
# Runs the full local verification gate before pushing or opening a PR:
#   1. Static architecture boundary & suppression guard
#   2. Shell script syntax checks
#   3. Headless SwiftPM unit test suite (including ArchitectureGuardTests)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -z "${DEVELOPER_DIR:-}" ] && ! xcode-select -p 2>/dev/null | grep -q "Xcode.app"; then
    if [ -d /Applications/Xcode.app ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    fi
fi

echo "==> Running architecture guard"
python3 -B "$ROOT/scripts/check-architecture.py" --root "$ROOT"

echo "==> Checking shell script syntax"
shell_scripts=()
for f in "$ROOT"/scripts/*.sh "$ROOT"/Tests/*.sh "$ROOT"/.githooks/*; do
    if [ -f "$f" ]; then
        shell_scripts+=("$f")
    fi
done
if [ "${#shell_scripts[@]}" -gt 0 ]; then
    bash -n "${shell_scripts[@]}"
fi

echo "==> Running Swift test suite"
swift test --package-path "$ROOT"

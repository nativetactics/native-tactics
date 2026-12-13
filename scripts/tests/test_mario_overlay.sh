#!/bin/sh
# Execute the production transfer logic with synthetic data and fixture hashes.
set -eu
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/nt-menu.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
export TMPDIR="$work"
cat Sources/NativeTactics/MarioOverlay.swift scripts/tests/test_mario_overlay.swift |
    xcrun swiftc -warnings-as-errors -module-cache-path "$work/modules" -o "$work/check" -
"$work/check"

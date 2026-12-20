#!/bin/bash
# Exercise the release preflight without compiling or publishing an app.
set -euo pipefail
packager="$(cd "$(dirname "$0")/.." && pwd)/package_app.sh"
scratch=$(mktemp -d)
scratch=$(cd "$scratch" && pwd -P)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/project/scripts" "$scratch/bin"
cp "$packager" "$scratch/project/scripts/"
cat > "$scratch/project/scripts/engine_kit.py" <<'PY'
import os, sys
if sys.argv[1:] != ["check-bundled"]:
    sys.exit(19)
sys.exit(int(os.environ.get("TEST_KIT_STATUS", "0")))
PY
printf '#!/bin/sh\necho SWIFT_REACHED "$@"\nexit 17\n' > "$scratch/bin/swift"
chmod +x "$scratch/bin/swift"
unset NT_SPARKLE_DIST NT_SPARKLE_FEED_URL NT_SPARKLE_PUBLIC_KEY
cd "$scratch/project"
git init -q
git add .
git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm fixture

run_release() {
  result=0
  PATH="$scratch/bin:$PATH" NATIVETACTICS_RELEASE_BUILD=1 bash scripts/package_app.sh "$@" > "$scratch/output.log" 2>&1 || result=$?
}
expect_dirty() {
  run_release
  test "$result" = 1
  grep -q 'clean, unchanged Git checkout' "$scratch/output.log"
  if grep -q SWIFT_REACHED "$scratch/output.log"; then exit 1; fi
}
run_release
test "$result" = 17
grep -q SWIFT_REACHED "$scratch/output.log"
if grep -q NT_TEST_CLI "$scratch/output.log"; then exit 1; fi
TEST_KIT_STATUS=18 run_release
test "$result" = 18
if grep -q SWIFT_REACHED "$scratch/output.log"; then exit 1; fi
testroot="$scratch/Checks with spaces.noindex"
mkdir -p "$testroot/used" "$testroot/Bundle.APP"
touch "$testroot/used/marker"
ln -s "$testroot" "$testroot/link"
ln -s "$testroot/missing" "$testroot/broken"
run_release --test-cli "$testroot/new"
test "$result" = 17
grep -q 'SWIFT_REACHED .*NT_TEST_CLI' "$scratch/output.log"
test ! -e "$testroot/new"
for path in "$testroot/used" "$testroot/link/new" "$testroot/used/../new" \
  "$testroot/new.app" "$testroot/Bundle.APP/new" "$testroot/broken" \
  "$scratch/new" "$testroot/missing/new" relative ""; do
  run_release --test-cli "$path"
  test "$result" != 0
  grep -q 'Expected a new absolute test directory' "$scratch/output.log"
  if grep -q SWIFT_REACHED "$scratch/output.log"; then exit 1; fi
done
run_release --test-cli
test "$result" = 64
run_release --test-cli "$testroot/new" extra
test "$result" = 64
test -f "$testroot/used/marker"
test -L "$testroot/broken"
echo 'Bundled engine gate and test-only output checks passed.'
printf '\n' >> scripts/package_app.sh
expect_dirty
git add scripts/package_app.sh
expect_dirty
git restore --source=HEAD --staged --worktree scripts/package_app.sh
touch untracked.swift
expect_dirty
echo 'Release preflight: clean checkout, unstaged, staged and untracked cases passed.'

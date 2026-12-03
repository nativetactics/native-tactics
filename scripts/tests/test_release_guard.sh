#!/bin/bash
# Exercise the release preflight without compiling or publishing an app.
set -euo pipefail
packager="$(cd "$(dirname "$0")/.." && pwd)/package_app.sh"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir -p "$scratch/project/scripts" "$scratch/bin"
cp "$packager" "$scratch/project/scripts/"
printf '#!/bin/sh\necho SWIFT_REACHED\nexit 17\n' > "$scratch/bin/swift"
chmod +x "$scratch/bin/swift"
cd "$scratch/project"
git init -q
git add .
git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm fixture

run_release() {
  result=0
  PATH="$scratch/bin:$PATH" NATIVETACTICS_RELEASE_BUILD=1 bash scripts/package_app.sh > "$scratch/output.log" 2>&1 || result=$?
}
expect_dirty() {
  run_release
  test "$result" = 1
  grep -q 'clean, unchanged Git checkout' "$scratch/output.log"
  ! grep -q SWIFT_REACHED "$scratch/output.log"
}
run_release
test "$result" = 17
grep -q SWIFT_REACHED "$scratch/output.log"
printf '\n' >> scripts/package_app.sh
expect_dirty
git add scripts/package_app.sh
expect_dirty
git restore --source=HEAD --staged --worktree scripts/package_app.sh
touch untracked.swift
expect_dirty
echo 'Release preflight: clean checkout, unstaged, staged and untracked cases passed.'

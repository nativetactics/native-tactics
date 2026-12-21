#!/bin/bash
# Builds "Native Tactics.app" (release, ad-hoc signed) into dist/. Usage: scripts/package_app.sh [output dir]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=${1:-dist}
test_cli=0
if [ "$OUT" = "--test-cli" ]; then
  # A non-application bundle for private CLI testing. Require a fresh output
  # under a physical .noindex directory. Never replace a previous test library.
  [ "$#" = 2 ] || { echo "Usage: package_app.sh --test-cli NEW_DIRECTORY" >&2; exit 64; }
  OUT=$2
  python3 -IB - "$OUT" <<'PY'
import os, sys
from pathlib import Path
p = Path(sys.argv[1])
if (not p.is_absolute() or p != p.resolve() or not p.parent.is_dir() or
    not any(q.name.endswith(".noindex") for q in p.parents) or os.path.lexists(p) or
    any(q.suffix.lower() == ".app" for q in [p, *p.parents])):
    raise SystemExit("Expected a new absolute test directory below .noindex")
PY
  test_cli=1
fi
release_ref=""
validate_release_tree() {
  local current status
  current=$(git rev-parse --verify HEAD) || {
    echo 'package_app.sh: release builds require a Git checkout with a committed HEAD.' >&2
    return 1
  }
  status=$(GIT_OPTIONAL_LOCKS=0 git status --porcelain=v1 --untracked-files=normal --ignore-submodules=none) || return 1
  if [ "$current" != "$release_ref" ] || [ -n "$status" ]; then
    echo 'package_app.sh: release builds require a clean, unchanged Git checkout; use a clean worktree.' >&2
    return 1
  fi
}
if [ "${NATIVETACTICS_RELEASE_BUILD:-0}" = 1 ]; then
  release_ref=$(git rev-parse --verify HEAD 2>/dev/null) || {
    echo 'package_app.sh: release builds require a Git checkout with a committed HEAD.' >&2
    exit 1
  }
  validate_release_tree
fi
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/nt-clang-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/nt-swift-cache}"
export SWIFT_DRIVER_ENABLE_EXPLICIT_MODULES="${SWIFT_DRIVER_ENABLE_EXPLICIT_MODULES:-0}"
if [ -f scripts/l10n.py ] && [ -f Resources/Localizable.xcstrings ]; then
  python3 -B scripts/l10n.py check --strict
fi
python3 -IB scripts/engine_kit.py check-bundled
build_flags=(--disable-sandbox --build-system native -debug-info-format none -c release)
if [ "$test_cli" = 1 ]; then
  build_flags+=(-Xswiftc -DNT_TEST_CLI)
fi
if [ -n "${NT_BUILD_SCRATCH:-}" ]; then build_flags+=(--scratch-path "$NT_BUILD_SCRATCH"); fi
# Stable builds must keep the published feed and trust root.
if [ "${NATIVETACTICS_RELEASE_BUILD:-0}" = 1 ] && [ -f scripts/sparkle-release.env ]; then
  source scripts/sparkle-release.env
fi
sparkle="${NT_SPARKLE_DIST:-}"
app_version="${NT_APP_VERSION:-0.4.36}"
if [ -n "$sparkle${NT_SPARKLE_FEED_URL:-}${NT_SPARKLE_PUBLIC_KEY:-}" ]; then
  : "${NT_SPARKLE_DIST:?Set to the verified official Sparkle distribution directory}"
  : "${NT_SPARKLE_FEED_URL:?Set an HTTPS appcast URL}"
  : "${NT_SPARKLE_PUBLIC_KEY:?Set the Sparkle Ed25519 public key}"
  [ -f "$sparkle/Sparkle.framework/Sparkle" ] || { echo "Sparkle.framework not found" >&2; exit 1; }
  python3 -B scripts/sparkle_config.py validate "$app_version"
  build_flags+=(-Xswiftc -DNT_SPARKLE -Xswiftc -F -Xswiftc "$sparkle"
    -Xlinker -F -Xlinker "$sparkle" -Xlinker -framework -Xlinker Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
else
  [[ "$app_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
fi
swift build "${build_flags[@]}"
BIN=$(swift build "${build_flags[@]}" --show-bin-path)/NativeTactics
if [ -n "$release_ref" ]; then validate_release_tree; fi
FINAL_APP="$OUT/Native Tactics.app"
if [ "$test_cli" = 1 ]; then
  mkdir -m 700 "$OUT"
  mkdir -m 700 "$OUT/NativeTacticsData"
  FINAL_APP="$OUT/BuildTool.noindex"
fi
APP="$OUT/.Native Tactics.app.staging.$$"
BACKUP_APP="$OUT/.Native Tactics.app.prev.$$"
cleanup_stage() { rm -rf "$APP"; }
trap cleanup_stage EXIT
mkdir -p "$OUT"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NativeTactics"
if [ -n "$sparkle" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  ditto "$sparkle/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
  mkdir -p "$APP/Contents/Resources/Licenses"
  cp "$sparkle/LICENSE" "$APP/Contents/Resources/Licenses/Sparkle.txt"
fi
nt_host_payload=(nt-host/apply_nt_host.py nt-host/UPSTREAM_PIN nt-host/patches nt-host/headers
                 nt-host/include nt-host/games nt-host/tests)
if [ "${NATIVETACTICS_RELEASE_BUILD:-0}" = 1 ]; then
  git archive "$release_ref" -- Resources/engines Resources/tools Resources/profiles \
    | tar -x -C "$APP/Contents/Resources" --strip-components=1
  if git cat-file -e "$release_ref":Resources/Localizable.xcstrings 2>/dev/null; then
    git show "$release_ref":Resources/Localizable.xcstrings > "$APP/Contents/Resources/Localizable.xcstrings"
  fi
  if git cat-file -e "$release_ref":Resources/nt-intro-glow.mp4 2>/dev/null; then
    git show "$release_ref":Resources/nt-intro-glow.mp4 > "$APP/Contents/Resources/nt-intro-glow.mp4"
  fi
  if git cat-file -e "$release_ref":nt-host/apply_nt_host.py 2>/dev/null; then
    mkdir -p "$APP/Contents/Resources/nt-host"
    git archive "$release_ref" -- "${nt_host_payload[@]}" \
      | tar -x -C "$APP/Contents/Resources/nt-host" --strip-components=1
  fi
else
  cp -R Resources/engines Resources/tools Resources/profiles "$APP/Contents/Resources/"
  [ -f Resources/Localizable.xcstrings ] && cp Resources/Localizable.xcstrings "$APP/Contents/Resources/"
  [ -f Resources/nt-intro-glow.mp4 ] && cp Resources/nt-intro-glow.mp4 "$APP/Contents/Resources/"
  if [ -f nt-host/apply_nt_host.py ]; then
    mkdir -p "$APP/Contents/Resources/nt-host"
    cp -R "${nt_host_payload[@]}" "$APP/Contents/Resources/nt-host/"
  fi
fi
if [ "${NATIVETACTICS_RELEASE_BUILD:-0}" = 1 ] && [ -f "scripts/report/make_report_app.sh" ]; then
  zsh scripts/report/make_report_app.sh >/dev/null
fi
if [ -d "scripts/report/build/Сообщить о проблеме.app" ]; then
  mkdir -p "$APP/Contents/Resources/report"
  cp -R "scripts/report/build/Сообщить о проблеме.app" "$APP/Contents/Resources/report/"
fi
# Always strip excluded game assets (never ship RomFS literals.bin or extra/ dumps in app bundles)
rm -rf "$APP"/Contents/Resources/profiles/*/romfs-*/literals.bin \
       "$APP"/Contents/Resources/profiles/*/romfs-*/extra \
       "$APP"/Contents/Resources/profiles/*/glyph-sets/literals.bin 2>/dev/null || true
if find "$APP" -name 'literals.bin' -size +0c | grep -q .; then
  echo "package_app.sh: ERROR — non-empty literals.bin found in $APP; aborting build" >&2
  exit 1
fi
ACTOOL_ENV=""
[ -d "/Applications/Xcode.app/Contents/Developer" ] && ACTOOL_ENV="/Applications/Xcode.app/Contents/Developer"
if [ -d Resources/AppIcon.icon ] && DEVELOPER_DIR="${ACTOOL_ENV:-${DEVELOPER_DIR:-}}" xcrun --find actool >/dev/null 2>&1; then
  ICON_PLIST=$(mktemp /tmp/nt-icon-info.XXXXXX.plist)
  if DEVELOPER_DIR="${ACTOOL_ENV:-${DEVELOPER_DIR:-}}" xcrun actool Resources/AppIcon.icon --compile "$APP/Contents/Resources" --platform macosx \
      --minimum-deployment-target 14.0 --app-icon AppIcon \
      --output-partial-info-plist "$ICON_PLIST" >/dev/null 2>&1 \
      && [ -f "$APP/Contents/Resources/Assets.car" ] && [ -f "$APP/Contents/Resources/AppIcon.icns" ]; then
    rm -f "$ICON_PLIST"
  else
    rm -f "$ICON_PLIST"
    [ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
  fi
else
  [ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
fi
BUILD_DATE=$(date +%Y%m%d)
BUILD_CNT=$(git rev-list --count "${release_ref:-HEAD}" 2>/dev/null || echo 1)
VER="${BUILD_DATE}.${BUILD_CNT}"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Native Tactics</string>
<key>CFBundleDisplayName</key><string>Native Tactics</string>
<key>CFBundleExecutable</key><string>NativeTactics</string>
<key>CFBundleIdentifier</key><string>local.nativetactics</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$app_version</string>
<key>CFBundleVersion</key><string>$VER</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Native Tactics · MIT License</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
<key>CFBundleLocalizations</key><array><string>ru</string><string>en</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSLocalNetworkUsageDescription</key><string>Find a nearby Native Tactics host and join its video and P2 controller session.</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>Allow games launched from Native Tactics to connect to Bluetooth controllers (including Switch 2 controllers).</string>
<key>NSBonjourServices</key><array><string>_nativetactics._tcp</string></array>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [ -n "$sparkle" ]; then
  python3 -B scripts/sparkle_config.py configure "$app_version" "$APP/Contents/Info.plist"
fi
find "$APP" -name '__pycache__' -prune -exec rm -rf {} +
if [ -f scripts/build_receipt.py ]; then
  python3 -B scripts/build_receipt.py write "$APP"
fi
# Inspect the actual staged bundle, including the report app and generated assets.
python3 -IB scripts/engine_kit.py check-bundled --host "$APP/Contents/Resources/nt-host"
python3 -B scripts/check_payload.py "$APP"
if [ -n "$sparkle" ]; then
  # Preserve the signatures and entitlements of the official Sparkle helpers.
  # Do not deep-sign: it would rewrite nested Sparkle code.
  if [ -d "$APP/Contents/Resources/report" ]; then
    for report in "$APP/Contents/Resources/report/"*.app; do
      [ ! -d "$report" ] || codesign --verify --deep --strict "$report"
    done
  fi
  codesign --force -s - "$APP"
else
  codesign --force --deep -s - "$APP"
fi
codesign --verify --deep --strict "$APP"
if [ -f scripts/build_receipt.py ]; then
  python3 -B scripts/build_receipt.py verify "$APP" --strict
fi
# Atomically replace any previous app only after signing and receipt verification pass.
if [ "$test_cli" = 1 ]; then
  [ ! -e "$FINAL_APP" ] && [ ! -L "$FINAL_APP" ] || exit 1
  mv "$APP" "$FINAL_APP"
  trap - EXIT
  echo "$FINAL_APP"
  exit 0
fi
rm -rf "$BACKUP_APP"
HAD_PREV=0
if [ -e "$FINAL_APP" ]; then
  mv "$FINAL_APP" "$BACKUP_APP"
  HAD_PREV=1
fi
if mv "$APP" "$FINAL_APP"; then
  trap - EXIT
  rm -rf "$BACKUP_APP"
else
  if [ "$HAD_PREV" = 1 ] && [ -e "$BACKUP_APP" ] && [ ! -e "$FINAL_APP" ]; then
    mv "$BACKUP_APP" "$FINAL_APP" || true
  fi
  exit 1
fi
echo "$FINAL_APP"

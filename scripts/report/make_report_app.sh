#!/bin/zsh
# Builds «Сообщить о проблеме.app» (AppleScript applet + collect_report.sh inside) into ./build or into <out folder>.
# usage: zsh make_report_app.sh [<out folder>]
set -e
HERE=${0:A:h}; OUT=${1:-$HERE/build}; APP="$OUT/Сообщить о проблеме.app"
mkdir -p "$OUT"; rm -rf "$APP"
osacompile -o "$APP" "$HERE/report_app.applescript"
cp "$HERE/collect_report.sh" "$APP/Contents/Resources/collect_report.sh"; chmod +x "$APP/Contents/Resources/collect_report.sh"
/usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string local.nativetactics.report" "$APP/Contents/Info.plist" 2>/dev/null || \
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier local.nativetactics.report" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP" && echo "$APP"

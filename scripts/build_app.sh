#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/outputs/Codex 额度悬浮球.app"
BUILD="$ROOT/work/build"

cd "$ROOT"
mkdir -p "$BUILD" "$ROOT/work/clang-module-cache"
xcrun clang \
  -fobjc-arc \
  -fmodules \
  -fmodules-cache-path="$ROOT/work/clang-module-cache" \
  -mmacosx-version-min=13.0 \
  -framework AppKit \
  "$ROOT/Sources/ObjC/main.m" \
  -o "$BUILD/CodexQuotaBall"

mkdir -p "$APP/Contents/MacOS"
cp "$BUILD/CodexQuotaBall" "$APP/Contents/MacOS/CodexQuotaBall"
chmod +x "$APP/Contents/MacOS/CodexQuotaBall"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
echo "$APP"

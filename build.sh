#!/bin/bash
# 用法：./build.sh ｜ STRICT=1 ./build.sh（警告即失败）｜ ./build.sh --install（安装到 /Applications）
set -euo pipefail
cd "$(dirname "$0")"

APP="FigDeck.app"
STAGE="build/stage/$APP"
SDK="$(xcrun --sdk macosx --show-sdk-path)"

rm -rf build/stage
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"
plutil -lint Info.plist >/dev/null

FLAGS=(-O -whole-module-optimization -parse-as-library -swift-version 5
       -target arm64-apple-macos13.0 -sdk "$SDK" -module-name FigDeck)
if [[ "${STRICT:-0}" == "1" ]]; then FLAGS+=(-warnings-as-errors); fi

xcrun swiftc "${FLAGS[@]}" Sources/*.swift -o "$STAGE/Contents/MacOS/FigDeck"
cp Info.plist "$STAGE/Contents/Info.plist"
# 源码路径含本机用户名，默认不写入应用包；仅本地开发时用 FIGDECK_DEV=1 打开。
if [[ "${FIGDECK_DEV:-0}" == "1" ]]; then
  /usr/libexec/PlistBuddy -c "Add :FigDeckSourceDir string $(pwd)" "$STAGE/Contents/Info.plist"
fi
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || true)"
if [[ -n "$COMMIT" ]]; then
  /usr/libexec/PlistBuddy -c "Add :FigDeckCommit string $COMMIT" "$STAGE/Contents/Info.plist"
fi
cp Resources/*.json "$STAGE/Contents/Resources/"

codesign --force --sign - "$STAGE"
codesign --verify --strict "$STAGE"

rm -rf "./$APP"
mv "$STAGE" "./$APP"
echo "✅ 已生成 $(pwd)/$APP"

if [[ "${1:-}" == "--install" ]]; then
  if pgrep -x FigDeck >/dev/null; then echo "请先退出正在运行的 FigDeck"; exit 1; fi
  rm -rf "/Applications/$APP"
  ditto "./$APP" "/Applications/$APP"
  echo "✅ 已安装到 /Applications/$APP"
fi

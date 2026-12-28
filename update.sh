#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

fail() { echo "❌ $*" >&2; exit 1; }

app=/Applications/FigDeck.app
stage=
cleanup() {
  [[ -n "$stage" ]] || return 0
  if [[ -e "$stage/previous.app" ]]; then
    echo "旧版保留在 $stage/previous.app" >&2
  else
    rm -rf "$stage"
  fi
}

# 拉取可能更新本脚本，先让 bash 读完整个函数再执行。
main() {
  [[ $# == 0 || ( $# == 1 && $1 == --force ) ]] || fail "用法：./update.sh [--force]"
  [[ -e .git ]] || fail "当前目录不是 FigDeck 源码仓库。"
  local changes before after short
  changes=$(git status --porcelain --untracked-files=normal) || fail "无法检查工作区。"
  [[ -z "$changes" ]] || fail "有未提交的修改，请先提交或暂存到 git stash，再更新。"

  before=$(git rev-parse HEAD)
  echo "更新前：$before"
  git pull --ff-only || fail "无法快进更新，请检查网络、远端和分支状态。"
  after=$(git rev-parse HEAD)
  echo "更新后：$after"
  short=$(git rev-parse --short HEAD)
  if [[ "$before" == "$after" && "${1:-}" != --force && -d "$app" ]]; then
    echo "✅ 已是最新版本（${short}），无需更新"
    return 0
  fi

  echo "正在编译并验签…"
  ./build.sh || fail "构建失败，旧版未动。修复后请运行 ./update.sh --force"
  [[ ! -L "$app" ]] || fail "安装位置是符号链接，请先核对。"
  if [[ -e "$app" ]]; then
    [[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist") == cn.figdeck.console ]] ||
      fail "同名应用身份不符，已停止。"
  fi
  stage=$(mktemp -d "${app%/*}/.FigDeck.XXXXXXXX") || fail "无法写入应用程序目录。"
  trap cleanup EXIT
  ditto ./FigDeck.app "$stage/FigDeck.app" || fail "复制失败，旧版未动。"
  codesign --verify --strict --deep "$stage/FigDeck.app" || fail "验签失败，旧版未动。"

  local pids
  pids=$(pgrep -a -U "$UID" -x FigDeck || true)
  if [[ -n "$pids" ]]; then
    echo "正在请求 FigDeck 退出…"
    # macOS 的 pkill 不支持 -a 且要求信号参数置前，改用 pgrep -a + kill 兼容应用内自更新
    kill -TERM $pids 2>/dev/null || true
    local i
    for ((i=0; i<25; i++)); do
      pgrep -a -U "$UID" -x FigDeck >/dev/null || break
      sleep 0.1
    done
    pids=$(pgrep -a -U "$UID" -x FigDeck || true)
    if [[ -n "$pids" ]]; then
      kill -KILL $pids 2>/dev/null || true
      for ((i=0; i<15; i++)); do
        pgrep -a -U "$UID" -x FigDeck >/dev/null || break
        sleep 0.1
      done
    fi
    if pgrep -a -U "$UID" -x FigDeck >/dev/null; then
      fail "FigDeck 未能退出，原安装未动。请手动退出后运行 ./update.sh --force"
    fi
  fi

  if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
  if ! mv "$stage/FigDeck.app" "$app"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$app"; fi
    fail "安装失败，请检查应用程序目录。"
  fi
  open "$app" || fail "已安装，请手动打开 $app"
  rm -rf "$stage/previous.app"
  echo "✅ 已更新并启动 FigDeck（${short}）"
}

main "$@"

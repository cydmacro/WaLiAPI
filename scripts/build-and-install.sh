#!/usr/bin/env bash
#
# 本地打包并安装到 /Applications。
#
#   ./scripts/build-and-install.sh          # 打包 + 安装
#   ./scripts/build-and-install.sh --no-install   # 只打包，不安装
#
# 说明：
# - 打包依赖 tauri.conf.json 里 createUpdaterArtifacts=false。生成更新包需要上游
#   作者的 minisign 私钥，本地没有会直接构建失败。
# - Tauri 的 DMG 打包会消耗掉 bundle/macos/*.app（打完那个目录是空的），
#   所以安装只能从 DMG 里取，不能直接拷 macos/ 下的 .app。
# - 应用 identifier 为 waliapi.xiaofuge.cn，数据固定在
#   ~/Library/Application Support/waliapi.xiaofuge.cn/，重装不影响已有数据。
#
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

DO_INSTALL=1
[[ "${1:-}" == "--no-install" ]] && DO_INSTALL=0

echo "==> 检查工具链"
command -v pnpm >/dev/null || { echo "缺少 pnpm"; exit 1; }
RUSTC_VER="$(rustc -V | awk '{print $2}')"
echo "    rustc $RUSTC_VER（需 >= 1.89，notify-rust 4.18.0 的要求）"

[[ -d node_modules ]] || { echo "==> 安装前端依赖"; pnpm install; }

echo "==> 打包（release 全量优化，约 3-5 分钟）"
npm run tauri build

DMG="$(ls -t src-tauri/target/release/bundle/dmg/*.dmg 2>/dev/null | head -1)"
[[ -n "$DMG" ]] || { echo "未找到 DMG，构建可能失败"; exit 1; }
echo "==> 产物：$DMG ($(du -h "$DMG" | cut -f1))"

if [[ $DO_INSTALL -eq 0 ]]; then
  echo "==> 已跳过安装（--no-install）"
  exit 0
fi

echo "==> 挂载 DMG"
MNT="$(hdiutil attach "$DMG" -nobrowse -readonly | grep -o '/Volumes/.*' | head -1)"
trap 'hdiutil detach "$MNT" -quiet 2>/dev/null || true' EXIT

# .app 名称来自 tauri.conf.json 的 productName，不写死，从 DMG 里取
APP_SRC="$(ls -d "$MNT"/*.app 2>/dev/null | head -1)"
[[ -n "$APP_SRC" ]] || { echo "DMG 里没找到 .app"; exit 1; }
APP_NAME="$(basename "$APP_SRC")"

# 应用在跑就先退出，否则覆盖会失败（按 .app 路径匹配，与二进制名无关）
if pgrep -f "/Applications/$APP_NAME/Contents/MacOS/" >/dev/null 2>&1; then
  echo "==> 退出正在运行的旧实例"
  pkill -f "/Applications/$APP_NAME/Contents/MacOS/" || true
  sleep 2
fi

echo "==> 安装到 /Applications"

rm -rf "/Applications/$APP_NAME"
ditto "$APP_SRC" "/Applications/$APP_NAME"

VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "/Applications/$APP_NAME/Contents/Info.plist")"
echo "==> 已安装 /Applications/$APP_NAME（版本 $VER）"
echo "    启动：open -a \"${APP_NAME%.app}\"    网关：http://127.0.0.1:8777"

#!/bin/sh
# 一键本地验收并更新安装 VoiceDive：
#   1. 运行 swift test
#   2. 编译并签名 build/VoiceDive.app（保留本机开发证书以维持录屏/辅助功能权限）
#   3. 覆盖安装到 /Applications/VoiceDive.app 并校验签名
#   4. 静默重启应用（支持传入 --settings 启动后直接打开设置窗）
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> [1/4] Running swift test..."
swift test

echo "==> [2/4] Building & signing build/VoiceDive.app..."
scripts/bundle.sh

echo "==> [3/4] Installing to /Applications/VoiceDive.app..."
pkill -f "/Applications/VoiceDive.app/Contents/MacOS/VoiceDive" 2>/dev/null || true
sleep 0.4
rm -rf /Applications/VoiceDive.app
ditto "$ROOT/build/VoiceDive.app" /Applications/VoiceDive.app
codesign --verify --strict /Applications/VoiceDive.app

echo "==> [4/4] Launching /Applications/VoiceDive.app..."
open -n /Applications/VoiceDive.app --args --quiet "$@"
echo "Done! Installed $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' /Applications/VoiceDive.app/Contents/Info.plist)"

#!/bin/zsh
# 安装 IELTS Studio 同步引擎和每日定时任务（launchd）。
# 用法：scripts/install_sync.sh [--now]    --now 表示安装后立即跑一次
# 卸载：launchctl bootout gui/$(id -u)/local.ieltsstudio.sync && rm ~/Library/LaunchAgents/local.ieltsstudio.sync.plist
set -euo pipefail

ROOT="${0:A:h:h}"
DATA="$HOME/Library/Application Support/IELTSStudio"
LABEL="local.ieltsstudio.sync"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

mkdir -p "$DATA/sync" "$DATA/logs" "$HOME/Library/LaunchAgents"
cp "$ROOT/sync/ieltsync.py" "$DATA/sync/ieltsync.py"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>-I</string>
    <string>$DATA/sync/ieltsync.py</string>
    <string>daily</string>
  </array>
  <key>StartCalendarInterval</key>
  <array>
    <dict><key>Hour</key><integer>6</integer><key>Minute</key><integer>30</integer></dict>
    <dict><key>Hour</key><integer>18</integer><key>Minute</key><integer>30</integer></dict>
  </array>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$DATA/logs/launchd.out.log</string>
  <key>StandardErrorPath</key><string>$DATA/logs/launchd.err.log</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "已安装 $LABEL（每天 06:30 完整同步；18:30 补上当天没取完的答案，每月 1–7 日改为再完整同步一次）"

if [[ "${1:-}" == "--now" ]]; then
  launchctl kickstart "gui/$(id -u)/$LABEL"
  echo "已在后台启动一次同步，日志：$DATA/logs/sync.log"
fi

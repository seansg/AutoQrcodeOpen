#!/bin/bash
# 安裝 LINE QR Code 監控為 launchd 服務

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLIST_NAME="com.sean.qrcode-monitor"
PLIST_PATH="$HOME/Library/LaunchAgents/${PLIST_NAME}.plist"
PYTHON_PATH=$(which python3)

if [ -z "$PYTHON_PATH" ]; then
    echo "❌ 找不到 python3，請先安裝 Python 3"
    exit 1
fi

# 先停止舊服務並確保目錄存在
mkdir -p "$(dirname "$PLIST_PATH")"
mkdir -p "$SCRIPT_DIR/logs"
launchctl unload "$PLIST_PATH" 2>/dev/null

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${PLIST_NAME}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${PYTHON_PATH}</string>
        <string>${SCRIPT_DIR}/AutoLINE_scan_qrcode.command</string>
    </array>
    <key>WorkingDirectory</key>
    <string>${SCRIPT_DIR}</string>
    <key>KeepAlive</key>
    <true/>
    <key>RunAtLoad</key>
    <true/>
    <key>ProcessType</key>
    <string>Interactive</string>
    <key>StandardOutPath</key>
    <string>${SCRIPT_DIR}/logs/launchd_stdout.log</string>
    <key>StandardErrorPath</key>
    <string>${SCRIPT_DIR}/logs/launchd_stderr.log</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>DYLD_LIBRARY_PATH</key>
        <string>/opt/homebrew/opt/zbar/lib</string>
    </dict>
</dict>
</plist>
EOF

launchctl load "$PLIST_PATH"

echo "✅ 安裝完成！監控已啟動"
echo "   Python: $PYTHON_PATH"
echo "   腳本: $SCRIPT_DIR/AutoLINE_scan_qrcode.command"
echo ""
echo "管理指令:"
echo "  ./start_monitor_background.sh  # 啟動"
echo "  ./stop_monitor.sh              # 停止"
echo "  ./check_status.sh              # 查看狀態"

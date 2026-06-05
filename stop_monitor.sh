#!/bin/bash
# 停止 LINE QR Code 監控（使用 launchd）

PLIST="$HOME/Library/LaunchAgents/com.sean.qrcode-monitor.plist"

launchctl unload "$PLIST" 2>/dev/null
echo "🛑 監控已停止"

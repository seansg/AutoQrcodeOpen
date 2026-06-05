#!/bin/bash
# 啟動 LINE QR Code 監控（使用 launchd）

PLIST="$HOME/Library/LaunchAgents/com.sean.qrcode-monitor.plist"
SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/com.sean.qrcode-monitor.plist"

if ! [ -f "$PLIST" ]; then
    cp "$SOURCE" "$PLIST"
fi

# 先嘗試卸載（避免重複載入錯誤）
launchctl unload "$PLIST" 2>/dev/null
launchctl load "$PLIST"

echo "✅ 監控已啟動"
launchctl list | grep qrcode

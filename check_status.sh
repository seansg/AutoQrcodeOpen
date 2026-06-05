#!/bin/bash
# 檢查 LINE QR Code 監控程式狀態

echo "🔍 檢查監控狀態..."
echo ""

INFO=$(launchctl list | grep qrcode)
if [ -z "$INFO" ]; then
    echo "❌ 監控未運行"
    exit 1
fi

PID=$(echo "$INFO" | awk '{print $1}')
echo "✅ 監控運行中 (PID: $PID)"
echo ""
ps -p "$PID" -o pid,etime,command 2>/dev/null | tail -n +2

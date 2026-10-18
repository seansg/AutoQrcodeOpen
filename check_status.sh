#!/bin/bash
# 檢查 LINE QR Code 監控程式狀態

echo "🔍 檢查監控狀態..."
echo ""

INFO=$(launchctl list | awk '$3 == "com.sean.qrcode-monitor" {print $0}')
if [ -z "$INFO" ]; then
    echo "❌ 監控未運行（未載入 launchd 服務）"
    exit 1
fi

PID=$(echo "$INFO" | awk '{print $1}')
EXIT_CODE=$(echo "$INFO" | awk '{print $2}')

if ! [[ "$PID" =~ ^[0-9]+$ ]] || ! kill -0 "$PID" 2>/dev/null; then
    echo "❌ 監控未運行 / 啟動失敗 (PID: ${PID:-無}, 上次退出碼: ${EXIT_CODE:-未知})"
    if [ "$EXIT_CODE" = "78" ]; then
        echo "💡 退出碼 78 (EX_CONFIG): launchd 無法存取工作目錄或日誌路徑（請執行 ./start 重新同步啟動）"
    fi
    exit 1
fi

echo "✅ 監控運行中 (PID: $PID)"
echo ""
ps -p "$PID" -o pid,etime,command 2>/dev/null | tail -n +2

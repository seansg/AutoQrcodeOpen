# LINE QR Code 自動偵測監控 + Pionex 紅包自動領取 v3.1

自動偵測 LINE 視窗中的 QR code，開啟連結後自動點擊「立即領取紅包」和「開」按鈕。

## 功能特色

- ✅ 自動偵測 LINE 視窗中的 QR code
- ✅ 自動點擊 Pionex 紅包「立即領取」+「開」按鈕
- ✅ 支援雙通道手機推播（LINE / Telegram）：
  - 預設使用 LINE Messaging API 推播。
  - **LINE 額度滿時自動切換至 Telegram (TG)，次月 1 號自動切回 LINE**。
  - 登入過期時直傳高清 QR Code 卡片至手機，快速長按授權。
- ✅ 使用 Quartz API 截圖（不觸發權限對話框）
- ✅ 支援 RustDesk 遠端環境（CGEvent 滑鼠點擊）
- ✅ 即使 LINE 被其他視窗遮住、或在其他桌面（Space）也能截取
  （macOS 14+ 單視窗 Quartz 截圖已失效，自動改用 `screencapture -l` CLI）
- ✅ 多尺度模板比對 (OpenCV)
- ✅ 每小時自動重啟
- ✅ 完整的日誌記錄
- ✅ 自動清理舊日誌

## 設定參數

在 `AutoLINE_scan_qrcode.command` 頂部可調整：

```python
AUTOCLICK_PAGE_LOAD_WAIT   = 2.0   # 開啟瀏覽器後等待頁面載入的秒數
AUTOCLICK_AFTER_CLAIM_WAIT = 0.5   # 點完「立即領取」後等待「開」按鈕出現的秒數
AUTOCLICK_RETRY_INTERVAL   = 0.3   # 找不到按鈕時每次重試的間隔秒數
AUTOCLICK_MAX_RETRIES      = 15    # 每個按鈕最多重試次數
MONITOR_RESTART_INTERVAL   = 3600  # 自動重啟間隔秒數（預設 3600 = 每小時）
IDLE_THRESHOLD             = 10    # 系統閒置超過此秒數才刷新 LINE
```

## 使用方式

### 1. 直接執行 (前台模式)

```bash
python3 AutoLINE_scan_qrcode.command
```

### 2. 背景執行模式

```bash
./start_monitor_background.sh
```

### 3. 管理背景程序

```bash
./check_status.sh    # 檢查監控狀態
./view_logs.sh       # 查看即時日誌
./stop_monitor.sh    # 停止監控
```

## 命令列參數

```bash
python3 AutoLINE_scan_qrcode.command [選項]

選項:
  --clean-logs           啟動時清除舊日誌檔案 (預設: 啟用)
  --keep-logs N          保留最近 N 個日誌檔案 (預設: 5)
  --run-duration N       執行 N 秒後自動結束 (預設: 0 = 永不結束)
  --refresh-interval N   每 N 秒短暫激活 LINE 以刷新訊息 (預設: 10, 0 = 停用)
  --line-token TOKEN     LINE Messaging API Channel Access Token (亦可設定於 .env)
  --line-user-id UID     接收推播訊息的 LINE User ID (亦可設定於 .env)
  --tg-token TOKEN       Telegram Bot Token (亦可設定於 .env)
  --tg-chat-id CHAT_ID   接收推播訊息的 Telegram Chat ID (亦可設定於 .env)
  -h, --help             顯示說明訊息
```

## 系統需求

- Python 3.x
- macOS (使用 Quartz 框架)
- LINE 應用程式
- Safari（或其他 Chromium 瀏覽器，如 Chrome、Brave、Edge）

### 必要套件

腳本會自動安裝以下套件:

- opencv-python
- pyzbar
- pyobjc-framework-Quartz
- pyobjc-framework-Cocoa
- numpy

### 系統依賴

```bash
brew install zbar
```

### 權限需求

- **螢幕錄製**: 系統設定 → 隱私權與安全性 → 螢幕錄製 → 加入 python3
- **輔助使用**: 系統設定 → 隱私權與安全性 → 輔助使用 → 加入 python3

Python3 路徑：`/Users/sean/.asdf/installs/python/3.11.0/bin/python3`

## 檔案說明

- `AutoLINE_scan_qrcode.command` - 主程式
- `templates/btn_claim.png` - 「立即領取紅包」按鈕模板
- `templates/btn_open.png` - 「開」按鈕模板
- `start_monitor_background.sh` - 背景啟動腳本
- `check_status.sh` - 檢查監控狀態腳本
- `stop_monitor.sh` - 停止監控腳本
- `view_logs.sh` - 查看日誌腳本
- `logs/` - 日誌檔案目錄

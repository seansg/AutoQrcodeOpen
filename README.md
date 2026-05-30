# LINE QR Code 自動偵測監控 + Pionex 紅包自動領取 v2.6

自動偵測 LINE 視窗中的 QR code，開啟連結後自動點擊「立即領取紅包」和「開」按鈕。

## 功能特色

- ✅ 自動偵測 LINE 視窗中的 QR code
- ✅ 自動點擊 Pionex 紅包「立即領取」+「開」按鈕
- ✅ 使用 Quartz API 截圖（不觸發權限對話框）
- ✅ 支援 RustDesk 遠端環境（CGEvent 滑鼠點擊）
- ✅ 即使 LINE 被其他視窗遮住也能截取
- ✅ 多尺度模板比對 (OpenCV)
- ✅ 每小時自動重啟
- ✅ 完整的日誌記錄
- ✅ 自動清理舊日誌

## 設定參數

在 `AutoLINE_scan_qrcode.command` 頂部可調整：

```python
AUTOCLICK_PAGE_LOAD_WAIT   = 0.25  # 開啟瀏覽器後等待頁面載入的秒數
AUTOCLICK_AFTER_CLAIM_WAIT = 0.8   # 點完「立即領取」後等待「開」按鈕出現的秒數
AUTOCLICK_RETRY_INTERVAL   = 0.2   # 找不到按鈕時每次重試的間隔秒數
AUTOCLICK_MAX_RETRIES      = 10    # 每個按鈕最多重試次數
MONITOR_RESTART_INTERVAL   = 3600  # 自動重啟間隔秒數（每小時）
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
  --keep-logs N          保留最近 N 個日誌檔案 (預設: 0 = 刪除全部)
  -h, --help             顯示說明訊息
```

## 系統需求

- Python 3.x
- macOS (使用 Quartz 框架)
- LINE 應用程式
- Dia 瀏覽器（或其他 Chromium 瀏覽器）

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

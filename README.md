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
AUTOCLICK_PAGE_LOAD_WAIT   = 2.0   # 開啟瀏覽器後等待頁面載入的秒數（實際輪詢會於 0.2s 後立即開始）
AUTOCLICK_AFTER_CLAIM_WAIT = 0.5   # 點完「立即領取」後等待「開」按鈕出現的秒數
AUTOCLICK_RETRY_INTERVAL   = 0.3   # 找不到按鈕時每次重試的間隔秒數（快速輪詢為 0.15s）
AUTOCLICK_MAX_RETRIES      = 15    # 每個按鈕最多重試次數
MONITOR_RESTART_INTERVAL   = 3600  # 自動重啟間隔秒數（預設 3600 = 每小時）
IDLE_THRESHOLD             = 3     # 系統閒置超過此秒數才刷新 LINE（預設 3 秒）
```

## 使用方式

### 1. 啟動 / 重啟背景服務（推薦）

```bash
./start              # 自動同步至 ~/AutoQrcodeOpen、套用系統優化並啟動 launchd 服務
./stop               # 停止 launchd 服務
./check_status.sh    # 檢查監控狀態
./view_logs.sh       # 查看即時日誌
```

> **注意**：若專案位於 `Desktop` 或 `VirtualBuddyShared` 共享目錄下，直接執行 `./start` 會自動透過 `rsync` 同步至本地 `~/AutoQrcodeOpen` 並載入 `launchd`，避開 macOS `EX_CONFIG (78)` 權限限制。修改程式碼後請務必重新執行 `./start`。

### 2. 直接執行 (前台除錯模式)

```bash
python3 AutoLINE_scan_qrcode.command
```

## 命令列參數

```bash
python3 AutoLINE_scan_qrcode.command [選項]

選項:
  --clean-logs           啟動時清除舊日誌檔案 (預設: 啟用)
  --keep-logs N          保留最近 N 個日誌檔案 (預設: 5)
  --run-duration N       執行 N 秒後自動結束 (預設: 0 = 永不結束)
  --refresh-interval N   每 N 秒短暫激活 LINE 以刷新訊息 (預設: 5, 0 = 停用)
  --idle-threshold N     系統閒置超過 N 秒才刷新 LINE (預設: 3)
  --line-token TOKEN     LINE Messaging API Channel Access Token (亦可設定於 .env)
  --line-user-id UID     接收推播訊息的 LINE User ID (亦可設定於 .env)
  --tg-token TOKEN       Telegram Bot Token (亦可設定於 .env)
  --tg-chat-id CHAT_ID   接收推播訊息的 Telegram Chat ID (亦可設定於 .env)
  -h, --help             顯示說明訊息
```

## 新環境安裝與系統調整清單

### 1. 系統與 Homebrew 依賴

```bash
brew install python@3.11 zbar
```

### 2. Python 套件安裝

腳本啟動時會自動檢查並安裝，亦可手動執行：

```bash
pip3 install opencv-python pyzbar zxing-cpp pyobjc-framework-Quartz pyobjc-framework-Cocoa numpy
```

### 3. macOS 系統權限設定（必做）

1. **螢幕錄製 (Screen Recording)**：`系統設定 → 隱私權與安全性 → 螢幕錄製`
   - 加入執行用的 `python3`（以及 `Terminal` / `iTerm`）
2. **輔助使用 (Accessibility)**：`系統設定 → 隱私權與安全性 → 輔助使用`
   - 加入執行用的 `python3`（供 CGEvent 滑鼠移動、點擊與 `System Events` 使用）
3. **自動化 (Automation)**：`系統設定 → 隱私權與安全性 → 自動化`
   - 允許 `python3` 控制 `Safari` 與 `System Events`

### 4. Safari 瀏覽器設定（必做，加速自動點擊與免跳轉）

1. 開啟 Safari → `設定 (Settings) → 進階 (Advanced)` → 勾選最下方 **「顯示網頁開發者功能 (Show features for web developers)」**。
2. 頂部選單列點選 `開發 (Develop)` → 勾選 **「允許來自 Apple Events 的 JavaScript (Allow JavaScript from Apple Events)」**。
3. 先在 Safari 登入好派網（`https://www.pionex.com/zh-TW/sign`）。

### 5. macOS 與 LINE 閒置 / 防休眠設定

- **停用 LINE App Nap（防止背景斷線或畫面凍結）**（`./start` 已內建自動執行）：
  ```bash
  defaults write jp.naver.line.mac NSAppSleepDisabled -bool YES
  ```
- **LINE 視窗擺放**：將需要監控的聊天室（可雙擊拆出獨立聊天視窗）留在**當前桌面（Active Space）**，不可最小化（Cmd+M）或隱藏（Cmd+H）。
- **防止 Mac 系統睡眠**：
  ```bash
  sudo pmset -a sleep 0 displaysleep 0 disablesleep 1
  ```

### 6. `.env` 推播設定

於專案根目錄建立 `.env`：

```env
TELEGRAM_BOT_TOKEN=你的_TG_Bot_Token
TELEGRAM_CHAT_ID=你的_TG_Chat_ID
LINE_CHANNEL_ACCESS_TOKEN=選填_LINE_Token
LINE_USER_ID=選填_LINE_User_ID
```

## 近期調整與優化紀錄

1. **LINE 即時刷新與防凍結**：
   - `IDLE_THRESHOLD` 調降為 `3` 秒、`--refresh-interval` 調降為 `5` 秒。
   - `activate_line_for_refresh()` 改為遍歷畫面上**所有開啟的 LINE 聊天視窗**並快速掃過滑鼠游標後歸位，確保主視窗與獨立子視窗皆即時刷新。
   - `./start` 自動寫入 `NSAppSleepDisabled = YES`，關閉 macOS 對 LINE 的背景節流。
2. **紅包開啟與領取極速化**：
   - **直連領取頁**：抓到 `redPacketToken` 後直接正規化為 `https://www.pionex.com/zh-TW/balance/red-packet?redPacketToken=<TOKEN>&webPacket=true`，省去 `link.pionex.com` 兩次跳轉耗時與跨域 `SecurityError`。
   - **偵測短路優化**：先跑極速 `detect_qrcodes()`（約 3ms），命中時跳過 `detect_text_links()` 內耗時的 3 倍放大局部 OCR，優先開啟 Safari。
   - **點擊輪詢加速**：`_do_auto_click()` 初始等待縮短為 `0.2s`、JS 點擊輪詢間隔縮短為 `0.15s`，且系統通知改為背景非阻塞發送。
3. **Felisa 訊息與圖片轉傳優化**：
   - 文字轉傳格式簡化為單行：`Felisa: <訊息內容>`（不換行、無多餘前綴）；圖片標題簡化為 `Felisa:`。
   - 修正 `crop_line_image_card()` 改為由上往下偵測圖片上邊界，避免深色頂部截圖被腰斬。
   - 強化 `is_red_packet_image()`（結合 HSV 橘色比例、QR Code、獨立 OCR 關鍵字）與 `chart_keywords` 過濾，徹底阻擋紅包截圖或殘留文字被誤當成一般訊息轉傳。

## 檔案說明

- `AutoLINE_scan_qrcode.command` - 主程式
- `start` / `stop` - 啟動（含自動同步與系統參數設定）與停止腳本
- `com.sean.qrcode-monitor.plist` - `launchd` 服務設定檔
- `templates/btn_claim.png` - 「立即領取紅包」按鈕模板
- `templates/btn_open.png` - 「開」按鈕模板
- `check_status.sh` - 檢查監控狀態腳本
- `view_logs.sh` - 查看日誌腳本
- `logs/` - 日誌檔案目錄


### Ver3.1

- 新增雙通道推播備援（LINE / Telegram 自動切換）：
  - 預設優先使用 LINE Messaging API 推播。
  - 當偵測到 LINE 當月推播額度用盡（主動查詢已達上限或發送遭遇 HTTP 429 / monthly limit）時，自動且無縫切換至 Telegram Bot 備援通道接管推播。
  - 次月 1 號自動檢測跨月並切回 LINE 主要推播通道，無需手動干預。
  - 支援 Telegram 發送文字及直傳高清 QR Code 登入卡片原圖（免依賴外部圖床，即時可靠）。
  - 支援於 `.env` 設定 `TELEGRAM_BOT_TOKEN`、`TELEGRAM_CHAT_ID` 及 CLI 參數 `--tg-token`、`--tg-chat-id`。
- 優化 Pionex 登入巡檢反饋與啟動時效：
  - 啟動時立即執行首次登入巡檢（消除原本 5 秒延遲），終端機顯示明確進度 log。
  - 巡檢已登入時立即發出本機 macOS 系統通知（不耗費 LINE/TG 推播額度），提供視覺確認。
  - Safari 尚未啟動時改為 30 秒後重試，修復舊版遇到 Safari 未開啟時直接推遲 24 小時的漏洞。
  - 修復 launchd plist 服務路徑與啟動腳本，確保背景服務永遠載入當前目錄最新程式。
- 極速領取重構與零延遲掃描優化：
  - 解決 macOS 14+ 下視窗截圖 API 阻塞（由每輪 90 秒劇降至 0.5~1.5 秒），即時捕捉新訊息。
  - 點擊領取全面改為純 JavaScript 高頻輪詢（每 0.2 秒一次），完全移除點擊前的截圖延遲，領取耗時由 64 秒降至 0.5~1.5 秒。
  - 精準判斷紅包結果：新增即時偵測「紅包已經領完，下次請早」，杜絕已被搶光卻誤報「已自動領取完成」的假陽性問題。
  - 清理舊版背景衝突程序，杜絕重複開啟瀏覽器分頁與競爭截圖問題。

### Ver3.0

- 新增 Pionex 背景心跳保持（Keep-Alive）：每天（每 24 小時，可自訂 `--heartbeat-interval`）自動透過 Safari 向 Pionex 發送輕量心跳請求，在背景保持 Token 活性並觸發自動刷新，降低 14 天 Session 到期頻率。
- 登入過期自動提取 QR Code 推播至 LINE：當偵測到 Pionex 登入過期或開啟紅包未登入時，自動在 Safari 打開登入頁面（`https://www.pionex.com/zh-TW/sign`），強制刷新並即時解碼全新 QR Code，將高清條碼圖片推播至手機 LINE，方便在手機端直接長按/掃描授權登入（免手動輸入 Google Authenticator）。

### Ver2.9

- 新增 Pionex 每日登入狀態巡檢：定時檢查 Safari 中的 Pionex 登入狀態（預設每 24 小時巡檢一次，可自訂 `--login-check-interval`），防止 14 天強制過期掉登入。
- 未登入持續提醒機制（`--unlogged-retry-interval`）：當處於未登入狀態時，縮短檢查間隔為每 5 分鐘持續巡檢並發出警報提醒，直到使用者完成登入為止；登入成功後自動恢復 24 小時巡檢週期並發送確認通知。
- 登入過期常駐浮動橫幅（HUD Panel）：未登入時於螢幕右上角彈出原生常駐毛玻璃提示橫幅，附帶「前往 Safari 登入」按鈕，直到登入後自動銷毀。
- 整合 LINE Messaging API 遠端推播：支援透過 `.env` 設定 `LINE_CHANNEL_ACCESS_TOKEN` 與 `LINE_USER_ID`，登入過期、領取紅包、登入恢復時即時推播手機通知。
- 紅包領取頁面未登入防呆檢測：當開啟紅包頁面跳轉至 `/sign`、`/login` 或需要登入時，自動觸發即時告警並中止無效重試，同時將 Safari 置前。

### Ver2.8

- 升級 QR Code 解碼引擎：整合 `zxing-cpp`（現代 C++ 高效能 QR 解碼器）作為主要解碼引擎，並保留 `pyzbar` 作為備用雙重保障。
- 大幅提升高難度 QR 辨識率：成功解決群組聊天中手機截圖、高密度模組、微縮尺寸與模糊 QR code 無法被 pyzbar 辨識的問題（實測解碼耗時從無解降至 3ms 內）。
- 優化依賴管理：自動安裝並載入 `zxing-cpp`，具備更穩健的模組載入機制。

### Ver2.7

- 支援 macOS 14+ 視窗截圖（透過 screencapture CLI fallback）。
- 整合 Vision OCR 支援純文字 Pionex 連結偵測。
- 優化自動點擊流程（JS 注入優先，模板比對 fallback）。

### Ver2.5

- 新增定期自動重啟功能：使用 `--restart-interval` 設定重啟間隔（秒）
- 改善後台程序管理：優化了停止腳本，可正確處理重啟迴圈和子程序
- Python 腳本新增 `--run-duration` 參數，支援運行時間限制

### Ver2.4

- 新增自動清理日誌功能：預設啟動時自動刪除舊日誌檔案
- 日誌檔案整理：所有日誌統一存放至 `logs/` 資料夾
- 優化日誌管理：支援保留最近 N 個日誌檔案的選項
- 更新 .gitignore：自動忽略 logs 資料夾和 .log 檔案

### Ver2.3

- 修復 zbar 警告訊息：限制條碼偵測僅針對 QR code，避免 databar 解碼器產生警告
- 優化效能：減少不必要的條碼類型掃描，提升偵測速度

### Ver2.2

- 修復重複偵測問題：增加歷史記錄追蹤，確保每個 QR code 只處理一次
- 優化邏輯：只在成功截取視窗時更新狀態，避免狀態被意外重置
- 提升效能：避免重複開啟同一個連結，減少瀏覽器負擔

### Ver2.1

- 修復偵測邏輯：改用集合追蹤當前畫面的 QR codes
- 現在可以正確偵測多個不同的 QR code（當新 QR code 出現時觸發）
- 避免同一個 QR code 重複觸發，但不會阻止偵測新的 QR code
- 效能優化：檢查間隔從 2 秒縮短到 0.5 秒，提高反應速度

### Ver2

- 支援後台截圖：使用 kCGWindowListOptionAll 可截取被覆蓋的視窗
- 限制：LINE 在背景時不會更新聊天內容，需將視窗切到前台才能看到新訊息

### Ver1

- line chart window need on screen top

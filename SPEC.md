# SPEC — LINE QR Code 自動偵測監控 + Pionex 紅包自動領取

- **版本**：v3.1
- **主程式**：`AutoLINE_scan_qrcode.command`（Python 3.11，單檔腳本）
- **平台**：macOS（依賴 Quartz / Vision / AppleScript，不可跨平台）
- **執行模式**：長駐背景程序（launchd KeepAlive）或前台直接執行

---

## 1. 系統目標

持續監控 macOS 上 LINE 應用程式的視窗畫面，即時偵測其中出現的 Pionex（派網）紅包連結（QR code 或純文字連結），偵測到後自動以 Safari 開啟連結，並自動點擊網頁上的「立即領取紅包」與「開」按鈕，完成無人值守的紅包領取。

### 非目標

- 不處理非 Pionex 的 QR code / 連結（偵測到會記錄後跳過）
- 不支援 macOS 以外的平台
- 不做多顯示器支援（截圖以主顯示器為準）

---

## 2. 系統架構

```
┌─────────────────────────────────────────────────────────┐
│  launchd (com.sean.qrcode-monitor.plist, KeepAlive)     │
│    └── 主程序（每 MONITOR_RESTART_INTERVAL 秒自我重啟）   │
│          └── 監控主迴圈（每 0.5 秒一輪）                  │
│                ├── LINE 視窗截圖（Quartz CGWindowList）  │
│                ├── QR code 解碼（zxing-cpp + pyzbar + 前處理）│
│                ├── OCR 文字連結偵測（Vision framework）  │
│                ├── URL 去重與過濾（redPacketToken）      │
│                ├── 開啟瀏覽器（Safari 優先）             │
│                └── 背景執行緒：自動點擊紅包按鈕           │
│                      ├── 模板比對（OpenCV multiscale）  │
│                      ├── JavaScript 點擊（AppleScript） │
│                      └── CGEvent 滑鼠點擊（fallback）   │
└─────────────────────────────────────────────────────────┘
```

### 2.1 主要相依套件

| 類別 | 套件 / 工具 | 用途 |
|------|------------|------|
| 截圖 | pyobjc-framework-Quartz | CGWindowList 視窗截圖（免 screencapture 權限對話框） |
| QR 解碼 | zxing-cpp (主要), pyzbar (備用) | 高速、高密度/微縮 QR code 解碼 |
| 影像處理 | opencv-python、numpy | 前處理、模板比對 |
| OCR | macOS Vision framework（objc 動態載入） | 偵測純文字紅包連結 |
| 自動化 | osascript（AppleScript）、Quartz CGEvent | 激活應用、JS 注入點擊、滑鼠模擬 |

啟動時若 import 失敗，程式會自動 `pip install` 必要套件後重試；zbar 缺失則提示安裝並退出。

---

## 3. 功能規格

### 3.1 LINE 視窗擷取（`get_line_window_image`）

- 透過 `CGWindowListCopyWindowInfo` 列舉所有視窗，篩選 owner 名稱含 `"LINE"` 且尺寸 > 300×300 的視窗。
- 單視窗截取採三層策略（`_capture_window_by_id`）：
  1. `CGWindowListCreateImage`（`kCGWindowListOptionIncludingWindow`）——舊版 macOS 可用；macOS 14+ 此 API 單視窗模式已失效（永遠回傳 None）
  2. `screencapture -x -o -l <window_id>` CLI（v2.7 新增）——走新版截圖服務，**可截取其他桌面（Space）或被遮蔽的視窗**，每視窗約 100ms
  3. 全螢幕截圖後依視窗 bounds 裁切（`_capture_window_by_id_fallback`）——僅適用於 active 桌面上未被遮蔽的視窗
- 截圖直接從 CGImage raw data（BGRA）轉 numpy array，避開 AppKit 主線程限制。
- 回傳 `[(frame, window_id, bounds), ...]`，找不到視窗回傳 `None`。

### 3.2 QR code 偵測（`detect_qrcodes`）

偵測策略（早期退出：任一步驟成功即返回）：

1. **zxing-cpp 原始影像解碼**（v2.8 新增）：現代 C++ 引擎，耗時約 2~10ms，對群組聊天手機截圖中的微縮、高密度、模糊 QR code 辨識率極佳。
2. **pyzbar 原始影像解碼**（備用引擎）：限定 `QRCODE` symbol。
3. 失敗則做前處理後逐一解碼（依序嘗試 zxing-cpp 與 pyzbar）：
   - 灰階
   - 2 倍放大（INTER_CUBIC）
   - 放大後自適應二值化（Gaussian, block=11, C=2）
4. 全部失敗且 `save_debug=True` 時，將原圖與各前處理影像存到 `debug_screenshots/`（僅程式啟動後第一輪）。

### 3.3 OCR 文字連結偵測（`detect_text_links`）

- 使用 Vision `VNRecognizeTextRequest`（fast 模式，語言 `en` + `zh-Hant`）對 LINE 視窗截圖做文字辨識。
- v2.7 起直接重用 QR 偵測已截取的畫面（numpy → PNG bytes → `VNImageRequestHandler initWithData`），不再重複截圖。
- 比對規則（容忍 OCR 錯字）：
  - 文字含 `pionex` 的常見誤判變體（`10nex`、`plonex`、`pioncx`）且含 `link.pionex` 或 `.com/`
  - 或文字含 `redpackettoken=`
- 命中後由 `extract_pionex_url` 以 regex 抽出 `redPacketToken`（及可選 `referral`），並直接正規化為桌面網頁直連 URL：
  `https://www.pionex.com/zh-TW/balance/red-packet?redPacketToken=<token>&webPacket=true`（跳過 `link.pionex.com` 轉址延遲與跨域 `SecurityError`）
- 若同畫面已由 `detect_qrcodes` 抓到 QR code，會傳入 `skip_card_ocr=True` 略過耗時的 3 倍放大局部紅包卡 OCR。
- Vision 載入失敗時此功能靜默停用（僅啟動時 warning）。

### 3.4 URL 過濾與去重

- 每輪彙整所有視窗的 QR + OCR URL，與 `processed_urls`（歷史已處理集合）做差集取新 URL。
- **以 `redPacketToken` 為去重主鍵**（`processed_tokens`）：同一紅包因參數順序不同產生的不同 URL 只處理一次。
- 網域與路徑正規化：所有含 `redPacketToken` 的連結統一轉換為 `https://www.pionex.com/zh-TW/balance/red-packet?redPacketToken=<token>&webPacket=true`。
- 過濾條件：URL 需同時含 `pionex` 與 `redpackettoken`（不分大小寫），否則記錄後跳過。
- 去重集合同時持久化於 `logs/claimed_red_packets.json`，避免重啟後重複領取同一紅包。

### 3.5 開啟瀏覽器

- 偵測到新紅包 URL 後：
  1. **立即以 `open -a Safari <url>` 開啟**；Safari 失敗（CalledProcessError / FileNotFoundError）則 fallback `webbrowser.open()`（系統預設瀏覽器）。
  2. 開啟成功後，立即啟動 daemon 背景執行緒執行自動點擊，並以 `subprocess.Popen` 非阻塞發送 macOS 系統通知（不阻塞監控與點擊迴圈）。

### 3.6 自動點擊紅包按鈕（`auto_click_pionex_buttons` / `_do_auto_click`）

流程分兩步，v2.7 起皆以「**JS 點擊優先重試**，視覺定位僅作 fallback」執行（舊版先做模板比對，曾在頁面載入中的黑畫面上以 0.887 信心度誤判工具列元件）：

**前置**
- 設定 `_claiming_in_progress = True`（暫停 LINE 刷新，見 3.7），記錄開始時間。
- 初始等待縮短為 `0.2s` 即立刻開始輪詢 DOM，無需死等 `2.0s`。
- 需要 `templates/btn_claim.png`、`templates/btn_open.png` 模板圖作為視覺 fallback。

**步驟一：點擊「立即領取紅包」**
- 最多重試 `AUTOCLICK_MAX_RETRIES`（15）次，快速輪詢間隔 `0.15s`。
- 每次重試順序：
  1. **JS 點擊**（見 3.6.3）——頁面 DOM 就緒即成功，不受載入中黑畫面影響
  2. JS 找不到按鈕時做多尺度模板比對（見 3.6.2）——**先裁掉視窗頂部 110 邏輯點的工具列區域**避免誤判，命中後以 CGEvent 實體點擊（見 3.6.4）
- 15 次都失敗 → 記錄警告並中止本次領取。

**步驟二：點擊「開」**
- 等待 `0.15s` 讓彈窗出現，隨後每 `0.15s` 重試 JS 點擊，最多 `AUTOCLICK_MAX_RETRIES` 次（等彈窗 DOM 出現）。
- 全部失敗才用 CGEvent 點擊視窗幾何中心（水平 50%、垂直 59%）。

#### 3.6.1 瀏覽器視窗選擇（`get_browser_window_screenshot`）

- 候選瀏覽器：`Safari`（最優先）、Chrome、Firefox、Arc、Brave、Edge、Opera、Vivaldi。
- 尺寸門檻：寬 ≥ 300、高 ≥ 200。
- 排序：視窗標題含 Pionex 關鍵字（`派網`/`pionex`/`紅包`/`red-packet`/`red packet`）者優先，其次按面積由大到小。
- 依序嘗試截圖，第一個成功者即採用。

#### 3.6.2 多尺度模板比對（`find_template_multiscale`）

- `cv2.matchTemplate`（TM_CCOEFF_NORMED）灰階比對，信心度門檻 0.65。
- 縮放範圍動態計算：模板以 3840px 寬（2x Retina of 1920）截取，依實際視窗寬算出基準縮放，再乘上 0.7~1.3 共 7 個尺度。
- 回傳按鈕中心點（截圖內物理像素座標）與信心度。

#### 3.6.3 JavaScript 點擊（`click_via_javascript`）

- 以 AppleScript 注入 JS，遍歷 `button` / `div[class*=btn]` / `a` 等元素，按文字內容比對：
  - claim：文字含「立即」且（「領取」或「紅包」）
  - open：文字為「開」或含「打開紅包」
- 瀏覽器分派：Safari 用 `do JavaScript ... in front document`；Chrome 系用 `execute active tab ... javascript`；其他瀏覽器不支援直接回傳 False。
- 若瀏覽器未開啟「允許 Apple Events 執行 JavaScript」，記錄警告並回傳 False（觸發 CGEvent fallback）。

#### 3.6.4 CGEvent 實體點擊（`click_in_browser_window`）

- 先 AppleScript activate 瀏覽器並置前，重新讀取最新視窗 bounds（activate 可能移動視窗）。
- 視窗內物理座標 ÷ Retina 縮放比 + 視窗邏輯原點 = 螢幕邏輯座標。
- 以 CGEvent 送出 MouseMoved → LeftMouseDown → LeftMouseUp。
- 適用於 RustDesk 等遠端環境；**需要螢幕解鎖且滑鼠可控**。

### 3.7 LINE 訊息刷新（`activate_line_for_refresh`）

解決 LINE 在背景時訊息不更新的問題：

- 每 `--refresh-interval`（預設 5s）將 LINE activate 到前台，並以 CGEvent 依序讓滑鼠閃過所有開啟的 LINE 聊天視窗再移回原位，強制所有視窗重繪刷新。
- **抑制條件**（避免干擾使用者與領取流程）：
  - 系統閒置時間（`ioreg` HIDIdleTime）< `IDLE_THRESHOLD`（3s）→ 使用者正在操作，跳過
  - `_claiming_in_progress` 為 True → 正在領取，跳過
  - 距上次領取開始 < 5s → 跳過

### 3.8 系統對話框自動關閉（`dismiss_system_dialogs`）

- 每 5 秒（非領取中）檢查 `UserNotificationCenter` 的視窗，自動點擊「好」/「OK」按鈕，處理如「無法連接 SeaniPad」等干擾對話框。

### 3.9 Pionex 登入狀態巡檢與過期告警（v2.9/v3.0）

- **每日定期巡檢（`check_pionex_login_status`）**：
  - 透過 Safari AppleScript 檢查 Pionex 登入 Token（`KEY_SIGNED`、`key_account_token`）與當前 URL / DOM。
  - 預設每 `--login-check-interval`（24 小時）自動巡檢一次。
- **背景心跳保持（Keep-Alive，v3.0 新增）**：
  - 預設每 `--heartbeat-interval`（24 小時 / 每天）在 Safari 背景向 Pionex 發送輕量心跳 API 請求，維持 Token 活性並觸發自動刷新，降低 14 天 Session 到期頻率。
- **未登入持續提醒（Persistent Alert）**：
  - 若偵測到 14 天過期掉登入（或尚未登入），巡檢間隔自動切換為每 `--unlogged-retry-interval`（預設 5 分鐘）持續巡檢、播放警報音並彈出常駐毛玻璃提示橫幅，直到使用者完成登入。
  - 使用者完成登入後，自動發出登入成功通知，並恢復 24 小時定期巡檢週期。
- **雙通道遠端推播與額度備援（v3.1 新增）**：
  - 整合 LINE Messaging API 與 Telegram Bot 雙通道推播。
  - 預設以 LINE 為主要通道；發送遭遇 HTTP 429（或額度 API 查詢已達上限）時，自動將當月推播無縫切換至 Telegram (TG)。
  - 跨月自動檢測（持久化於 `.notification_state.json`）：次月 1 號自動恢復 LINE 為優先通道。
  - 支援文字訊息及 Telegram 原生直傳 QR Code 高清原圖（免依賴外部圖床）。
- **登入過期自動提取 QR Code 推播（v3.0 新增）**：
  - 當偵測到登入失效時，自動在 Safari 開啟登入頁面（`https://www.pionex.com/zh-TW/sign`）。
  - 自動從頁面 `<canvas>` 提取登入 QR Code 並以 `zxing-cpp` 解碼為 App 授權深層連結（`pionex://login/...`）。
  - 將全新登入 QR Code 圖片即時推播至使用者手機，方便在手機端直接點擊圖片進行條碼掃描授權（免輸入 Google Authenticator）。
- **領取時未登入防呆**：
  - 開啟紅包連結後若頁面跳轉至 `/sign`、`/login` 或需要登入，自動中止盲目重試，並發出高優先級通知將 Safari 置前與推播登入 QR 連結至手機。

### 3.10 自我重啟機制

- 未指定 `--run-duration` 時進入自動重啟模式：每輪執行 `MONITOR_RESTART_INTERVAL`（3600s）後結束 `start_monitor()`，等 2 秒重啟（記憶體/狀態歸零），並發系統通知。
- 配合 launchd `KeepAlive`，程序異常退出也會被重新拉起。

### 3.11 日誌

- 同時輸出到 console（launchd 導向 `logs/launchd_stdout.log`）與 `logs/qrcode_monitor_<timestamp>.log`。
- 啟動時預設清理舊日誌，保留最近 `--keep-logs`（5）個。
- 每 10 秒輸出一次心跳（檢查次數、已處理數、連續截圖失敗數）。

---

## 4. 可調參數

### 4.1 程式碼頂部常數

| 常數 | 預設 | 說明 |
|------|------|------|
| `AUTOCLICK_PAGE_LOAD_WAIT` | 2.0s | 開瀏覽器後等頁面載入 |
| `AUTOCLICK_AFTER_CLAIM_WAIT` | 0.5s | 點完「立即領取」後等「開」彈窗 |
| `AUTOCLICK_RETRY_INTERVAL` | 0.3s | 找不到按鈕的重試間隔 |
| `AUTOCLICK_MAX_RETRIES` | 15 | 每個按鈕最大重試次數 |
| `MONITOR_RESTART_INTERVAL` | 3600s | 自我重啟週期 |
| `IDLE_THRESHOLD` | 3s | 系統閒置超過此秒數才刷新 LINE |
| `DAILY_LOGIN_CHECK_INTERVAL` | 86400s | 每日登入狀態巡檢間隔（24小時） |
| `UNLOGGED_RETRY_INTERVAL` | 60s | 未登入狀態時持續提醒與截取間隔（1分鐘） |

### 4.2 命令列參數

| 參數 | 預設 | 說明 |
|------|------|------|
| `--clean-logs` | 啟用 | 啟動時清舊日誌 |
| `--keep-logs N` | 5 | 保留最近 N 個日誌 |
| `--run-duration N` | 0 | 執行 N 秒後結束（0 = 自動重啟模式） |
| `--refresh-interval N` | 5 | 每 N 秒激活 LINE 刷新（0 = 停用） |
| `--idle-threshold N` | 3 | 系統閒置超過 N 秒才刷新 LINE |
| `--login-check-interval N` | 86400 | 每 N 秒檢查一次 Safari Pionex 登入狀態（0 = 停用） |
| `--unlogged-retry-interval N` | 300 | 未登入時重複提醒的間隔秒數（預設: 300 = 5分鐘） |
| `--line-token TOKEN` | .env | LINE Messaging API Channel Access Token |
| `--line-user-id UID` | .env | 接收推播通知的 LINE User ID |
| `--tg-token TOKEN` | .env | Telegram Bot Token |
| `--tg-chat-id CHAT_ID` | .env | 接收推播通知的 Telegram Chat ID |

---

## 5. 部署與運維

| 檔案 | 用途 |
|------|------|
| `com.sean.qrcode-monitor.plist` | launchd LaunchAgent（RunAtLoad + KeepAlive，Interactive，設定 `DYLD_LIBRARY_PATH` 指向 zbar） |
| `start` | 自動同步目錄至 `~/AutoQrcodeOpen`、停用 LINE App Nap (`NSAppSleepDisabled`)、展延螢幕錄製提示、複製 plist 到 `~/Library/LaunchAgents/` 並 `launchctl load` |
| `stop` | `launchctl unload` |
| `check_status.sh` / `view_logs.sh` | 狀態檢查 / 日誌查看 |
| `templates/btn_claim.png`、`templates/btn_open.png` | 按鈕模板圖（3840px 寬螢幕下截取） |

### 5.1 系統權限需求

- **螢幕錄製**：python3 需加入「隱私權與安全性 → 螢幕錄製」（Quartz 視窗截圖）
- **輔助使用**：python3 需加入「輔助使用」（CGEvent 滑鼠事件、System Events）
- **Safari**：需啟用「允許來自 Apple Events 的 JavaScript」（開發選單）才能走 JS 點擊路徑，否則自動 fallback 到實體點擊

`./start` 會自動偵測可用的 `python3`（優先 `/Users/sean/.asdf/installs/python/3.11.0/bin/python3` 或 `/opt/homebrew/opt/python@3.11/bin/python3.11`）並動態寫入 `com.sean.qrcode-monitor.plist`。

---

## 6. 已知限制與注意事項

1. **LINE 不會繪製「完全不可見」的視窗**：聊天視窗在其他桌面（Space）或被完全遮住時，LINE 停止重繪，截圖只能拿到凍結的舊畫面，新訊息中的 QR code 偵測不到。**收紅包的聊天視窗必須放在 active 桌面上**（可被部分遮擋）。每 5 秒的「激活 LINE 並掃過所有開啟的 LINE 聊天視窗」加上 `NSAppSleepDisabled` 可確保即時刷新，但仍不可最小化視窗。
2. **CGEvent 點擊需要實體/遠端桌面環境**：螢幕鎖定時 JS 點擊仍可運作（Safari 需前述設定），但 CGEvent fallback 會失效。
3. **「開」按鈕 fallback 採固定比例定位**（寬 50%、高 59%），Pionex 改版頁面佈局時需要調整；主要路徑（JS 依按鈕文字搜尋）不受佈局影響。
4. **模板比對對 UI 改版敏感**：按鈕外觀改變需重新截取 `templates/` 模板。
5. **去重狀態持久化**：已領取的 Token 持久化於 `logs/claimed_red_packets.json`，避免每小時重啟後重複開啟。
6. **OCR fast 模式有誤判率**：以錯字變體白名單緩解，token regex 仍可能因 OCR 錯字漏抓。
7. **`debug_screenshots/` 會持續累積**（目前已達數千張），無自動清理機制。
8. **多顯示器**：Retina 縮放比只取主顯示器，副螢幕上的視窗座標換算可能不準。
9. **系統睡眠會中斷監控**：headless 運行時需 `sudo pmset -a sleep 0` 或以 caffeinate 常駐防睡眠。

---

## 7. 主流程時序

```
每 0.5s 迴圈：
  ├── 每 10s：輸出心跳日誌
  ├── 每 refresh_interval (5s) 且系統閒置 > 3s：激活 LINE 並掃過所有聊天視窗刷新
  ├── 每 5s（非領取中）：自動關閉系統錯誤對話框
  ├── 截取所有 LINE 視窗
  │     ├── 每個視窗：先跑極速 QR 解碼 (~3ms) → 再跑 OCR 連結偵測 (若已有 QR 則跳過 3x 局部卡 OCR)
  │     └── 彙整 URL → 正規化為 webPacket 直連網址 → token 去重
  ├── 對每個新紅包 URL：
  │     ├── 立即以 Safari 開啟直連網址
  │     ├── 背景非阻塞發送系統通知
  │     └── 背景執行緒自動點擊：
  │           等 0.2s → [每 0.15s JS 點「立即領取」；失敗才模板比對+CGEvent × ≤15 次]
  │             → 等 0.15s → [每 0.15s JS 點「開」× ≤15 次]
  │             → 全失敗才 CGEvent 點視窗中心(50%, 59%) → 完成
  └── 檢查「🐻熊熊福利社—交流群」Felisa 新訊息/非紅包圖片 → 單行格式轉傳 Telegram
```

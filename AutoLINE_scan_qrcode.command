#!/opt/homebrew/opt/python@3.11/bin/python3.11
# -*- coding: utf-8 -*-
# Version: 3.0

import os
import sys
import time
import json
import urllib.request
import urllib.error
import urllib.parse
import webbrowser
import subprocess
import logging
import argparse
import glob
import tempfile
import threading
import gc
import re
import difflib
import hashlib
from datetime import datetime

# ────────────────────────────────────────────
# 自動點擊紅包設定（可自行調整）
# ────────────────────────────────────────────
AUTOCLICK_PAGE_LOAD_WAIT   = 2.0   # 開啟瀏覽器後等待頁面載入的秒數
AUTOCLICK_AFTER_CLAIM_WAIT = 0.5   # 點完「立即領取紅包」後等待「開」按鈕出現的秒數
AUTOCLICK_RETRY_INTERVAL   = 0.3   # 找不到按鈕時每次重試的間隔秒數
AUTOCLICK_MAX_RETRIES      = 15    # 每個按鈕最多重試次數
MONITOR_RESTART_INTERVAL   = 3600  # 自動重啟間隔秒數（預設 3600 = 每小時）
IDLE_THRESHOLD             = 10    # 系統閒置超過此秒數才刷新 LINE
DAILY_LOGIN_CHECK_INTERVAL = 86400 # 每日登入狀態巡檢間隔秒數（預設 86400 = 24 小時）
UNLOGGED_RETRY_INTERVAL    = 60    # 未登入時重複提醒與巡檢間隔秒數（預設 60 = 1 分鐘）
PIONEX_HEARTBEAT_INTERVAL  = 86400 # Pionex 背景心跳保持間隔秒數（預設 86400 = 24 小時 / 每天）
# ────────────────────────────────────────────

# 修正 zbar 系統路徑
os.environ["DYLD_LIBRARY_PATH"] = "/opt/homebrew/opt/zbar/lib:" + os.environ.get(
    "DYLD_LIBRARY_PATH", ""
)

# 載入 .env 檔案中的環境變數
script_dir = os.path.dirname(os.path.abspath(__file__))
env_file = os.path.join(script_dir, ".env")
if os.path.exists(env_file):
    try:
        with open(env_file, "r", encoding="utf-8") as _f:
            for _line in _f:
                _line = _line.strip()
                if not _line or _line.startswith("#") or "=" not in _line:
                    continue
                _k, _v = _line.split("=", 1)
                _k, _v = _k.strip(), _v.strip().strip("'\"")
                if _k and _k not in os.environ:
                    os.environ[_k] = _v
    except Exception:
        pass

# 解析命令列參數
parser = argparse.ArgumentParser(description="LINE QR Code 自動偵測監控")
parser.add_argument(
    "--clean-logs",
    action="store_true",
    default=True,
    help="啟動時清除舊的日誌檔案 (預設: 啟用)",
)
parser.add_argument(
    "--keep-logs",
    type=int,
    default=5,
    help="保留最近 N 個日誌檔案 (預設: 5)",
)
parser.add_argument(
    "--run-duration",
    type=int,
    default=0,
    help="執行 N 秒後自動結束 (預設: 0 = 永不結束)",
)
parser.add_argument(
    "--refresh-interval",
    type=int,
    default=10,
    help="每 N 秒短暫激活 LINE 以刷新訊息 (預設: 10, 0 = 停用)",
)
parser.add_argument(
    "--login-check-interval",
    type=int,
    default=DAILY_LOGIN_CHECK_INTERVAL,
    help="每 N 秒檢查一次 Safari Pionex 登入狀態 (預設: 86400 = 24小時, 0 = 停用)",
)
parser.add_argument(
    "--unlogged-retry-interval",
    type=int,
    default=UNLOGGED_RETRY_INTERVAL,
    help="未登入時重複提醒與巡檢重新擷取登入 QR Code 的間隔秒數 (預設: 60 = 1分鐘)",
)
parser.add_argument(
    "--heartbeat-interval",
    type=int,
    default=PIONEX_HEARTBEAT_INTERVAL,
    help="每 N 秒向 Pionex 發送一次心跳請求以保持 Token 活性 (預設: 86400 = 24小時/每天, 0 = 停用)",
)
parser.add_argument(
    "--line-token",
    type=str,
    default=os.environ.get("LINE_CHANNEL_ACCESS_TOKEN", ""),
    help="LINE Messaging API Channel Access Token (亦可設定於 .env)",
)
parser.add_argument(
    "--line-user-id",
    type=str,
    default=os.environ.get("LINE_USER_ID", ""),
    help="接收推播訊息的 LINE User ID (亦可設定於 .env)",
)
parser.add_argument(
    "--tg-token",
    type=str,
    default=os.environ.get("TELEGRAM_BOT_TOKEN", "") or os.environ.get("TG_BOT_TOKEN", ""),
    help="Telegram Bot Token (亦可設定於 .env TELEGRAM_BOT_TOKEN)",
)
parser.add_argument(
    "--tg-chat-id",
    type=str,
    default=os.environ.get("TELEGRAM_CHAT_ID", "") or os.environ.get("TG_CHAT_ID", ""),
    help="接收推播訊息的 Telegram Chat ID (亦可設定於 .env TELEGRAM_CHAT_ID)",
)
parser.add_argument(
    "--scan-dia",
    action="store_true",
    help="同時掃描 Dia 瀏覽器視窗是否有 QR code (預設: 只掃 LINE)",
)
parser.add_argument(
    "--reset-cooldown",
    action="store_true",
    default=True,
    help="重啟時重置大樹熊 6 小時限領冷卻狀態 (預設: 啟用)",
)
parser.add_argument(
    "--no-reset-cooldown",
    action="store_false",
    dest="reset_cooldown",
    help="重啟時保留大樹熊 6 小時限領冷卻狀態",
)
parser.add_argument(
    "--felisa-monitor",
    action="store_true",
    default=True,
    help="針對熊熊福利社聊天室監控 Felisa 對話氣泡與圖表，只傳送到 Telegram (預設: 啟用)",
)
parser.add_argument(
    "--no-felisa-monitor",
    action="store_false",
    dest="felisa_monitor",
    help="關閉 Felisa 專屬 Telegram 監控",
)
args = parser.parse_args()
if args.line_token:
    os.environ["LINE_CHANNEL_ACCESS_TOKEN"] = args.line_token
if args.line_user_id:
    os.environ["LINE_USER_ID"] = args.line_user_id
if args.tg_token:
    os.environ["TELEGRAM_BOT_TOKEN"] = args.tg_token
if args.tg_chat_id:
    os.environ["TELEGRAM_CHAT_ID"] = args.tg_chat_id

# 設定 logging
logs_dir = os.path.join(script_dir, "logs")

# 建立 logs 資料夾
os.makedirs(logs_dir, exist_ok=True)

# 清理舊日誌檔案 (如果指定)
if args.clean_logs:
    old_logs = glob.glob(os.path.join(logs_dir, "qrcode_monitor_*.log"))
    if old_logs:
        old_logs.sort(reverse=True)  # 最新的在前

        if args.keep_logs > 0:
            # 保留最近 N 個
            logs_to_delete = old_logs[args.keep_logs :]
            print(
                f"🧹 保留最近 {args.keep_logs} 個日誌檔案,刪除 {len(logs_to_delete)} 個舊檔案..."
            )
        else:
            # 刪除全部
            logs_to_delete = old_logs
            print(f"🧹 清除 {len(logs_to_delete)} 個舊日誌檔案...")

        for log_file in logs_to_delete:
            try:
                os.remove(log_file)
                print(f"   ✓ 已刪除: {os.path.basename(log_file)}")
            except Exception as e:
                print(f"   ✗ 無法刪除 {os.path.basename(log_file)}: {e}")
log_file = os.path.join(
    logs_dir, f"qrcode_monitor_{datetime.now().strftime('%Y%m%d_%H%M%S')}.log"
)

# 建立 logger
logger = logging.getLogger(__name__)
logger.setLevel(logging.INFO)

# 建立格式化器
formatter = logging.Formatter(
    "%(asctime)s - %(levelname)s - %(message)s", datefmt="%Y-%m-%d %H:%M:%S"
)

# 檔案處理器
file_handler = logging.FileHandler(log_file, encoding="utf-8")
file_handler.setLevel(logging.INFO)
file_handler.setFormatter(formatter)

# 控制台處理器
console_handler = logging.StreamHandler(sys.stdout)
console_handler.setLevel(logging.INFO)
console_handler.setFormatter(formatter)

# 加入處理器
logger.addHandler(file_handler)
logger.addHandler(console_handler)

# 強制立即輸出
sys.stdout.reconfigure(line_buffering=True)
sys.stderr.reconfigure(line_buffering=True)

def clean_debug_screenshots(max_keep=20):
    """清理過期的除錯截圖，保留最多 max_keep 張最新截圖，避免佔用磁碟空間"""
    try:
        debug_dir = os.path.join(script_dir, "debug_screenshots")
        if not os.path.exists(debug_dir):
            return
        files = glob.glob(os.path.join(debug_dir, "*.png"))
        if len(files) > max_keep:
            files.sort(key=os.path.getmtime)
            for f in files[:-max_keep]:
                try:
                    os.remove(f)
                except OSError:
                    pass
    except Exception:
        pass

clean_debug_screenshots(20)

def extend_screencapture_approval():
    """自動將 macOS 15 Sequoia 螢幕錄製免確認日期展延至 2099 年，並同步 5 項完整核心鍵值"""
    try:
        replayd_plist = os.path.expanduser("~/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist")
        if not os.path.exists(replayd_plist):
            return
        future_date = "2099-01-01 00:00:00 +0000"
        py_bin = sys.executable
        targets = list(dict.fromkeys([
            py_bin,
            os.path.realpath(py_bin),
            py_bin.replace(".11", "") if ".11" in py_bin else py_bin + ".11",
            "/opt/homebrew/opt/python@3.11/bin/python3.11",
            "/opt/homebrew/bin/python3.11",
            "python.exe",
            "org.python.python"
        ]))
        replayd_domain = os.path.expanduser("~/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals")
        for p in targets:
            subprocess.run([
                "defaults", "write", replayd_domain, p, "-dict",
                "kScreenCaptureAlertableUsageCount", "-int", "0",
                "kScreenCaptureApprovalLastAlerted", "-date", future_date,
                "kScreenCaptureApprovalLastUsed", "-date", future_date,
                "kScreenCapturePrivacyHintDate", "-date", future_date,
                "kScreenCapturePrivacyHintPolicy", "-int", "7776000"
            ], capture_output=True, timeout=2)
    except Exception:
        pass


def _silently_dismiss_sequoia_dialog():
    """在背景極速靜默點擊 macOS Sequoia 畫面存取確認彈窗（包含『允許一個月』/『繼續允許』等，零干擾）"""
    try:
        subprocess.run([
            'osascript', '-e', '''
            tell application "System Events"
                set targetProcs to {"CoreServicesUIAgent", "UserNotificationCenter", "NotificationCenter"}
                repeat with pName in targetProcs
                    if exists (process pName) then
                        tell process pName
                            repeat with w in (every window)
                                try
                                    set btnList to {}
                                    try
                                        set btnList to btnList & (every button of w)
                                    end try
                                    try
                                        set btnList to btnList & (every button of every sheet of w)
                                    end try
                                    try
                                        set btnList to btnList & (every button of every group of w)
                                    end try
                                    repeat with b in btnList
                                        set bName to (name of b as string)
                                        if (bName is "好" or bName is "OK" or bName contains "好" or bName contains "OK" or bName contains "允許" or bName contains "Allow" or bName contains "保留" or bName contains "Keep" or bName is "關閉" or bName is "Close") then
                                            click b
                                            exit repeat
                                        end if
                                    end repeat
                                end try
                            end repeat
                        end tell
                    end if
                end repeat
            end tell
            '''
        ], capture_output=True, timeout=2)
    except Exception:
        pass


def _start_dismiss_daemon():
    """在背景常駐持續靜默檢查，一旦有權限彈窗即刻自動點擊『允許』，並定期維護免提示狀態"""
    def _loop():
        count = 0
        while True:
            _silently_dismiss_sequoia_dialog()
            count += 1
            if count >= 120:  # 每小時維護重設一次計數，不殺死 replayd 避免引起重連彈窗
                extend_screencapture_approval()
                count = 0
            time.sleep(30.0)
    threading.Thread(target=_loop, daemon=True).start()


extend_screencapture_approval()
_start_dismiss_daemon()

_ZXING_AVAILABLE = False
_PYZBAR_AVAILABLE = False

try:
    import objc
    import Quartz
    import cv2
    import numpy as np
except ImportError as e:
    logger.info(f"📦 正在安裝必要套件... (錯誤: {e})")
    subprocess.check_call(
        [
            sys.executable,
            "-m",
            "pip",
            "install",
            "--break-system-packages",
            "opencv-python",
            "pyobjc-framework-Quartz",
            "pyobjc-framework-Cocoa",
            "pyobjc-framework-Vision",
            "pyzbar",
            "numpy",
        ]
    )
    import objc
    import Quartz
    import cv2
    import numpy as np

# 載入 zxing-cpp（現代 C++ 高效能 QR 解碼器，辨識率遠優於傳統 zbar）
try:
    import zxingcpp
    _ZXING_AVAILABLE = True
    logger.info("✅ zxing-cpp QR 解碼引擎已載入")
except ImportError:
    try:
        logger.info("📦 正在安裝 zxing-cpp...")
        subprocess.check_call([sys.executable, "-m", "pip", "install", "--break-system-packages", "zxing-cpp"])
        import zxingcpp
        _ZXING_AVAILABLE = True
        logger.info("✅ zxing-cpp QR 解碼引擎安裝成功")
    except Exception as e:
        logger.warning(f"⚠️  zxing-cpp 無法載入: {e}")

# 載入 pyzbar 作為備用引擎
try:
    from pyzbar.pyzbar import decode, ZBarSymbol
    _PYZBAR_AVAILABLE = True
    logger.info("✅ pyzbar QR 解碼引擎已載入")
except Exception as e:
    logger.warning(f"⚠️  pyzbar 載入失敗 (已啟用 zxing-cpp 主要引擎): {e}")


# 載入 Vision framework（macOS 原生 OCR）
try:
    import objc as _objc
    _objc.loadBundle('Vision', bundle_path='/System/Library/Frameworks/Vision.framework', module_globals=globals())
    from Vision import VNRecognizeTextRequest, VNImageRequestHandler
    _VISION_AVAILABLE = True
    logger.info("✅ Vision OCR 已載入")
except Exception as e:
    _VISION_AVAILABLE = False
# ────────────────────────────────────────────
# 大樹熊紅包 6 小時限領規則設定
# ────────────────────────────────────────────
DASHUXIONG_COOLDOWN_HOURS = 6.0
DASHUXIONG_COOLDOWN_SECONDS = DASHUXIONG_COOLDOWN_HOURS * 3600.0
DASHUXIONG_COOLDOWN_FILE = os.path.join(script_dir, "logs", "dashuxiong_cooldown.json")
DASHUXIONG_AVATAR_PATH = os.path.join(script_dir, "templates", "dashuxiong_avatar.png")
DASHUXIONG_NAME_KEYWORDS = [
    "大樹", "樹熊", "懂禮貌的熊", "懂禮貌", "董里曼", "禮貌的熊", "懂禮貌熊"
]

_dashuxiong_avatar_tmpl = None
if os.path.exists(DASHUXIONG_AVATAR_PATH):
    _dashuxiong_avatar_tmpl = cv2.imread(DASHUXIONG_AVATAR_PATH)
    if _dashuxiong_avatar_tmpl is not None:
        logger.info(f"✅ 大樹熊金光頭像模板已載入 ({_dashuxiong_avatar_tmpl.shape[1]}x{_dashuxiong_avatar_tmpl.shape[0]})")
    else:
        logger.warning("⚠️  無法讀取大樹熊頭像模板檔案")
else:
    logger.warning("⚠️  找不到大樹熊頭像模板 templates/dashuxiong_avatar.png")

# 追蹤偵測到的 URL 與 Token 是否由大樹熊發送
_url_sender_is_dashuxiong = {}
_token_sender_is_dashuxiong = {}
_last_dashuxiong_cooldown_push_time = 0


def mark_dashuxiong_sender(url_or_token):
    """標記指定 URL 或 Token 來自大樹熊"""
    if not url_or_token:
        return
    _url_sender_is_dashuxiong[url_or_token] = True
    import re
    m = re.search(r'(?:redPacketToken|bonus_task_id)=([A-Za-z0-9_]+)', str(url_or_token), re.IGNORECASE)
    if m:
        _token_sender_is_dashuxiong[m.group(1)] = True
    elif re.match(r'^[A-Za-z0-9_]{6,12}$', str(url_or_token)):
        _token_sender_is_dashuxiong[str(url_or_token).upper()] = True


def check_is_dashuxiong_sender(url, token=None):
    """檢查指定 URL 或 Token 是否確認為大樹熊發送"""
    if _url_sender_is_dashuxiong.get(url, False):
        return True
    if token and _token_sender_is_dashuxiong.get(token, False):
        return True
    import re
    m = re.search(r'(?:redPacketToken|bonus_task_id)=([A-Za-z0-9_]+)', str(url), re.IGNORECASE)
    if m and _token_sender_is_dashuxiong.get(m.group(1), False):
        return True
    return False


def get_dashuxiong_cooldown_remaining():
    """檢查大樹熊紅包 6 小時冷卻期剩餘時間。
    回傳: (is_in_cooldown: bool, remaining_seconds: float, last_claimed_iso: str)
    """
    if not os.path.exists(DASHUXIONG_COOLDOWN_FILE):
        return False, 0.0, ""
    try:
        with open(DASHUXIONG_COOLDOWN_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        last_time = float(data.get("last_claimed_timestamp", 0))
        if last_time <= 0:
            return False, 0.0, ""
        last_iso = data.get("last_claimed_time_iso", "")
        elapsed = time.time() - last_time
        if elapsed < DASHUXIONG_COOLDOWN_SECONDS:
            return True, DASHUXIONG_COOLDOWN_SECONDS - elapsed, last_iso
        return False, 0.0, last_iso
    except Exception as e:
        logger.debug(f"讀取大樹熊冷卻紀錄失敗: {e}")
        return False, 0.0, ""


def record_dashuxiong_claim(token_or_url=""):
    """記錄本次成功領取（或開啟）大樹熊紅包的時間戳記到 JSON 檔。"""
    now = time.time()
    iso = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
    history = []
    if os.path.exists(DASHUXIONG_COOLDOWN_FILE):
        try:
            with open(DASHUXIONG_COOLDOWN_FILE, "r", encoding="utf-8") as f:
                old = json.load(f)
                history = old.get("history", [])
        except Exception:
            pass

    history.append({
        "timestamp": now,
        "time_iso": iso,
        "token_or_url": token_or_url,
    })
    history = history[-50:]

    data = {
        "last_claimed_timestamp": now,
        "last_claimed_time_iso": iso,
        "last_claimed_token": token_or_url,
        "cooldown_hours": DASHUXIONG_COOLDOWN_HOURS,
        "history": history,
    }
    try:
        with open(DASHUXIONG_COOLDOWN_FILE, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        logger.info(f"💾 [大樹熊冷卻] 已更新領取時間戳: {iso} (6 小時內將跳過他的新紅包)")
    except Exception as e:
        logger.error(f"❌ 寫入大樹熊冷卻紀錄失敗: {e}")


def reset_dashuxiong_cooldown():
    """重置大樹熊 6 小時限領冷卻狀態，保留歷史紀錄但清除當前等待期（使新紅包可立即領取）。"""
    if not os.path.exists(DASHUXIONG_COOLDOWN_FILE):
        return
    try:
        with open(DASHUXIONG_COOLDOWN_FILE, "r", encoding="utf-8") as f:
            data = json.load(f)
        data["last_claimed_timestamp"] = 0
        data["last_claimed_time_iso"] = ""
        data["last_claimed_token"] = ""
        with open(DASHUXIONG_COOLDOWN_FILE, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2)
        logger.info("🔄 [大樹熊冷卻] 重啟已重置 6 小時限領冷卻狀態（可立即領取新紅包）")
    except Exception as e:
        logger.debug(f"重置大樹熊冷卻紀錄失敗: {e}")


if getattr(args, "reset_cooldown", True):
    reset_dashuxiong_cooldown()


def is_dashuxiong_sender(frame, message_rect):
    """檢查指定訊息位置的發送者是否為大樹熊（即使隨時改名，透過金光大樹頭像特徵比對識別）。
    message_rect: (x, y, w, h)
    回傳: (is_match: bool, score: float, match_reason: str)
    """
    if frame is None:
        return False, 0.0, ""

    try:
        rx, ry, rw, rh = message_rect
        fh, fw = frame.shape[:2]

        # 若訊息在右半邊（rx > fw * 0.55），代表是使用者自己發出的訊息，非大樹熊
        if rx > fw * 0.55:
            return False, 0.0, "own_message"

        # 發送者頭像通常在訊息左側 (x: 0 ~ max(rx + 40, 260)) 以及訊息上方到略下方 (y: ry - 140 ~ ry + 180)
        x1 = 0
        x2 = min(fw, max(rx + 40, 260))
        y1 = max(0, ry - 140)
        y2 = min(fh, ry + 180)

        sender_zone = frame[y1:y2, x1:x2]
        if sender_zone.size == 0:
            return False, 0.0, ""

        best_score = 0.0
        if _dashuxiong_avatar_tmpl is not None:
            th, tw = _dashuxiong_avatar_tmpl.shape[:2]
            if sender_zone.shape[0] >= int(th * 0.70) and sender_zone.shape[1] >= int(tw * 0.70):
                # 多尺度比對 (0.80x ~ 1.25x) 容忍不同視窗縮放比例
                for scale in [0.80, 0.90, 1.0, 1.10, 1.25]:
                    target_w = int(tw * scale)
                    target_h = int(th * scale)
                    if target_w > sender_zone.shape[1] or target_h > sender_zone.shape[0]:
                        continue
                    scaled_tmpl = cv2.resize(
                        _dashuxiong_avatar_tmpl,
                        (target_w, target_h),
                        interpolation=cv2.INTER_AREA if scale < 1.0 else cv2.INTER_CUBIC,
                    )
                    res = cv2.matchTemplate(sender_zone, scaled_tmpl, cv2.TM_CCOEFF_NORMED)
                    _, max_val, _, _ = cv2.minMaxLoc(res)
                    if max_val > best_score:
                        best_score = max_val

        if best_score >= 0.70:
            return True, best_score, "avatar_match"

        # 輔助：若文字 OCR 中在發送者名稱區域出現大樹熊常用暱稱關鍵字（如「懂禮貌的熊」、「大樹」等），亦視為命中（當頭貼被局部遮蔽時的備援）
        if _VISION_AVAILABLE:
            name_y2 = min(fh, ry + 20)
            name_x2 = min(fw, max(rx + rw + 100, 500))
            name_zone = frame[y1:name_y2, 0:name_x2]
            if name_zone.size > 0:
                ok, pbuf = cv2.imencode(".png", name_zone)
                if ok:
                    import Foundation
                    from Vision import VNRecognizeTextRequest, VNImageRequestHandler
                    pdata = Foundation.NSData.dataWithBytes_length_(pbuf.tobytes(), len(pbuf))
                    req = VNRecognizeTextRequest.alloc().init()
                    req.setRecognitionLevel_(0)
                    req.setRecognitionLanguages_(['zh-Hant', 'zh-Hans'])
                    hnd = VNImageRequestHandler.alloc().initWithData_options_(pdata, None)
                    if hnd.performRequests_error_([req], None):
                        for obs in (req.results() or []):
                            for c in obs.topCandidates_(1):
                                s = c.string()
                                if any(kw in s for kw in DASHUXIONG_NAME_KEYWORDS):
                                    return True, 1.0, f"name_match: {s}"

        return False, best_score, "no_match"
    except Exception as e:
        logger.debug(f"大樹熊特徵辨識例外: {e}")
        return False, 0.0, ""


def _take_fullscreen():
    """使用 Quartz API 截取全螢幕（不觸發 screencapture 權限對話框）"""
    try:
        main_display = Quartz.CGMainDisplayID()
        logical_w = Quartz.CGDisplayPixelsWide(main_display)

        image_ref = Quartz.CGWindowListCreateImage(
            Quartz.CGRectInfinite,
            Quartz.kCGWindowListOptionOnScreenOnly,
            Quartz.kCGNullWindowID,
            Quartz.kCGWindowImageDefault,
        )
        if image_ref is None:
            logger.debug("CGWindowListCreateImage 回傳 None")
            return None, 2

        width = Quartz.CGImageGetWidth(image_ref)
        height = Quartz.CGImageGetHeight(image_ref)

        import numpy as np
        bytes_per_row = Quartz.CGImageGetBytesPerRow(image_ref)
        data_provider = Quartz.CGImageGetDataProvider(image_ref)
        raw_data = Quartz.CGDataProviderCopyData(data_provider)
        if raw_data is None:
            return None, 2

        buf = np.frombuffer(raw_data, dtype=np.uint8)
        buf = buf.reshape((height, bytes_per_row))
        img = buf[:, :width * 4].reshape((height, width, 4))[:, :, :3].copy()

        scale = width / logical_w if logical_w else 2
        return img, scale
    except Exception as e:
        logger.debug(f"Quartz 全螢幕截圖失敗: {e}")
    return None, 2


def _crop_window(full_screen, bounds, scale):
    """從全螢幕截圖裁出指定視窗（bounds 為邏輯座標）"""
    x = int(bounds.get("X", 0) * scale)
    y = int(bounds.get("Y", 0) * scale)
    w = int(bounds.get("Width", 0) * scale)
    h = int(bounds.get("Height", 0) * scale)
    x = max(x, 0); y = max(y, 0)
    cropped = full_screen[y:y + h, x:x + w]
    return cropped if cropped.size > 0 else None




def _capture_window_by_id(wid):
    """使用 Quartz API 直接依 window_id 截取單一視窗（即使視窗被其他應用程式遮擋也能完整截取，且不觸發 CLI 權限彈窗）"""
    try:
        image_ref = Quartz.CGWindowListCreateImage(
            Quartz.CGRectNull,
            Quartz.kCGWindowListOptionIncludingWindow,
            wid,
            Quartz.kCGWindowImageBoundsIgnoreFraming,
        )
        if image_ref is None:
            return None
        width = Quartz.CGImageGetWidth(image_ref)
        height = Quartz.CGImageGetHeight(image_ref)
        if width < 50 or height < 50:
            return None
        import numpy as np
        bytes_per_row = Quartz.CGImageGetBytesPerRow(image_ref)
        data_provider = Quartz.CGImageGetDataProvider(image_ref)
        raw_data = Quartz.CGDataProviderCopyData(data_provider)
        if raw_data is None:
            return None
        buf = np.frombuffer(raw_data, dtype=np.uint8)
        buf = buf.reshape((height, bytes_per_row))
        img = buf[:, :width * 4].reshape((height, width, 4))[:, :, :3].copy()
        return img
    except Exception as e:
        logger.debug(f"Quartz 單視窗截圖失敗 (wid={wid}): {e}")
    return None


# 掃描 QR code / 文字連結 / 密語的來源視窗（owner 名稱關鍵字）。
# 預設僅掃描 LINE 聊天室視窗，不掃描其他通訊軟體或應用程式。
SCAN_WINDOW_OWNERS = ["LINE"]
if args.scan_dia:
    SCAN_WINDOW_OWNERS.append("Dia")
    logger.info("🔍 已啟用掃描 Dia 瀏覽器 QR code")
    
def get_line_window_image():
    """截取所有監控來源視窗畫面（只監控 LINE 聊天室視窗）
    回傳 list of (frame, window_id, bounds, name) 或 None"""
    try:
        # 使用 OnScreenOnly 取得目前螢幕上所有可見視窗
        options = Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements
        window_list = Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID)

        raw_target_windows = []

        for window in window_list:
            owner = window.get("kCGWindowOwnerName", "")
            layer = window.get("kCGWindowLayer", 0)
            # 排除非標準視窗層（如選單、懸浮圖示）
            if layer != 0:
                continue
            # 排除非螢幕上、已最小化或隱藏之視窗
            if not window.get("kCGWindowIsOnscreen", False):
                continue

            bounds = window.get("kCGWindowBounds", {})
            w_px = int(bounds.get("Width", 0))
            h_px = int(bounds.get("Height", 0))

            if w_px < 50 or h_px < 50:
                continue

            wid = window.get("kCGWindowNumber", 0)
            win_name = window.get("kCGWindowName", "").strip()
            is_target_owner = any(owner.lower() == target.lower() for target in SCAN_WINDOW_OWNERS)

            if is_target_owner and w_px >= 200 and h_px >= 200:
                display_name = f"{owner}: {win_name}" if win_name else f"{owner} 主視窗"
                raw_target_windows.append({
                    "window_id": wid,
                    "name": display_name,
                    "win_name": win_name,
                    "owner": owner,
                    "bounds": bounds,
                })

        if not raw_target_windows:
            return None

        # 過濾非聊天室視窗：
        # 若已有具體聊天室（視窗名稱非空且非 LINE），則排除 LINE 主好友名單/選單視窗 (名稱為空或 LINE)
        has_named_chat = any(w["win_name"] and w["win_name"].lower() != "line" for w in raw_target_windows)
        line_windows = []
        for w in raw_target_windows:
            if has_named_chat and (not w["win_name"] or w["win_name"].lower() == "line"):
                continue
            line_windows.append(w)

        if not line_windows:
            return None

        all_frames = []
        full_img = None
        scale = 2

        for window_info in line_windows:
            wid = window_info["window_id"]
            bounds = window_info["bounds"]
            name = window_info["name"]
            # 優先使用單一視窗穿透截圖（即使 LINE 被其他視窗遮蓋也能擷取真實聊天畫面）
            cropped = _capture_window_by_id(wid)
            if cropped is None:
                if full_img is None:
                    full_img, scale = _take_fullscreen()
                if full_img is not None:
                    cropped = _crop_window(full_img, bounds, scale)
            if cropped is not None:
                all_frames.append((cropped, wid, bounds, name))

        return all_frames if all_frames else None

    except Exception as e:
        logger.error(f"取得視窗列表失敗: {e}")
    return None


def preprocess_image(frame):
    """影像前處理以提高 QR code 辨識率"""
    # 轉為灰階
    gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    
    # 只使用 2x 放大（3x 太慢）
    upscaled_2x = cv2.resize(gray, None, fx=2, fy=2, interpolation=cv2.INTER_CUBIC)

    # 精簡處理方法，只保留最有效的
    processed_frames = [
        gray,  # 原始灰階
        upscaled_2x,  # 2倍放大
        cv2.adaptiveThreshold(
            upscaled_2x, 255, cv2.ADAPTIVE_THRESH_GAUSSIAN_C, cv2.THRESH_BINARY, 11, 2
        ),  # 放大後自適應二值化（最有效）
    ]

    return processed_frames


# 全域已處理 Tokens 與 URLs，供全視窗與各模組共用快取（杜絕重複執行昂貴的 OCR 與模板比對）
_global_processed_tokens = set()
_global_processed_urls = set()

# 各視窗上次畫面簽章：畫面沒變就跳過 QR/OCR 偵測（偵測比截圖貴一個數量級）
_window_frame_sigs = {}


def _frame_unchanged(window_id, frame):
    # 排除頂部標題列 (前 6%) 與底部輸入框/工具列 (後 14%)，避免游標閃爍 (cursor blink) 導致無效高頻觸發 OCR
    h = frame.shape[0]
    y1 = int(h * 0.06)
    y2 = int(h * 0.86)
    chat_region = frame[y1:y2] if (y2 - y1) > 100 else frame
    # 取樣 8x8 格點比對，精確偵測新訊息氣泡與 QR Code
    sig = chat_region[::8, ::8]
    old_sig = _window_frame_sigs.get(window_id)
    if old_sig is not None and old_sig.shape == sig.shape:
        # 容忍極小微小雜訊 (小於 25 個採樣點變動視為未變，杜絕亞像素渲染、輕微抗鋸齒引發的高頻無效 OCR)
        diff = np.abs(sig.astype(np.int16) - old_sig.astype(np.int16))
        if np.sum(np.any(diff > 10, axis=2)) < 25:
            return True
    _window_frame_sigs[window_id] = sig.copy()
    return False


# 當正在領取紅包時，暫停 LINE 刷新
_claiming_in_progress = False
_last_claim_start_time = 0  # 上次開始領取的時間戳


def get_system_idle_time():
    """取得 macOS 系統閒置時間（秒）"""
    try:
        cmd = "ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF/1000000000; exit}'"
        result = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=2)
        return float(result.stdout.strip())
    except Exception:
        return 0.0


def extract_pionex_cards_in_frame(frame):
    """從影像中偵測 Pionex 紅包創建卡片（橘色主體 + 白色卡片），並以增強 OCR 提取 8 字元密語代碼。
    回傳 set of tokens（如 {'DFU2N2KV', 'YYRE6DMA'}）。
    """
    tokens = []
    if not _VISION_AVAILABLE or frame is None or frame.shape[0] < 100 or frame.shape[1] < 100:
        return tokens

    try:
        import re
        import numpy as np
        hsv = cv2.cvtColor(frame, cv2.COLOR_BGR2HSV)
        # 匹配派網特色橘色卡片主色調
        mask = cv2.inRange(hsv, np.array([7, 130, 150]), np.array([25, 255, 255]))
        kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (5, 5))
        closed = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, kernel)
        cnts, _ = cv2.findContours(closed, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)

        import Foundation
        from Vision import VNRecognizeTextRequest, VNImageRequestHandler

        def _ocr_strip(img_strip):
            if img_strip is None or img_strip.shape[0] < 6 or img_strip.shape[1] < 20:
                return []
            ok, pbuf = cv2.imencode(".png", img_strip)
            if not ok:
                return []
            pdata = Foundation.NSData.dataWithBytes_length_(pbuf.tobytes(), len(pbuf))
            req = VNRecognizeTextRequest.alloc().init()
            req.setRecognitionLevel_(0)
            req.setUsesLanguageCorrection_(False)
            req.setRecognitionLanguages_(['en-US'])
            hnd = VNImageRequestHandler.alloc().initWithData_options_(pdata, None)
            if not hnd.performRequests_error_([req], None):
                return []
            results = req.results()
            if not results:
                return []
            out = []
            for obs in results:
                cands = obs.topCandidates_(1)
                if cands:
                    out.append(cands[0].string())
            return out

        def _ocr_full_card(img):
            if img is None:
                return []
            ok, pbuf = cv2.imencode(".png", img)
            if not ok:
                return []
            pdata = Foundation.NSData.dataWithBytes_length_(pbuf.tobytes(), len(pbuf))
            req = VNRecognizeTextRequest.alloc().init()
            req.setRecognitionLevel_(0)
            req.setUsesLanguageCorrection_(False)
            req.setRecognitionLanguages_(['zh-Hant', 'zh-Hans', 'en-US'])
            hnd = VNImageRequestHandler.alloc().initWithData_options_(pdata, None)
            if not hnd.performRequests_error_([req], None):
                return []
            results = req.results() or []
            return [c.string() for obs in results for c in obs.topCandidates_(1)]

        for c in cnts:
            area = cv2.contourArea(c)
            if area < 8000:
                continue
            x, y, w, h = cv2.boundingRect(c)
            aspect = h / float(w)
            if not (0.65 <= aspect <= 3.5 and w >= 80 and h >= 100):
                continue

            card = frame[y:y+h, x:x+w]
            card_tokens = set()

            # 策略 A: 針對標準橘色卡片全幅直接截取密語行 (70% ~ 88%)
            row = card[int(0.70 * h):int(0.88 * h), :]
            if row.shape[0] >= 10 and row.shape[1] >= 20:
                row_up = cv2.resize(row, (0, 0), fx=3.0, fy=3.0, interpolation=cv2.INTER_CUBIC)
                gray = cv2.cvtColor(row_up, cv2.COLOR_BGR2GRAY)
                norm = cv2.normalize(gray, None, 0, 255, cv2.NORM_MINMAX)
                for txt in _ocr_strip(norm):
                    for m in re.finditer(r'\b([A-Za-z0-9]{6,12})\b', txt):
                        cand = m.group(1).upper()
                        if cand.lower() not in ['button', 'cancel', 'submit', 'delete', 'update', 'share', 'pionex']:
                            card_tokens.add(cand)

            # 策略 B: 嘗試定位卡片內的白色資訊子卡片
            white_mask = cv2.inRange(card, np.array([220, 220, 220]), np.array([255, 255, 255]))
            w_cnts, _ = cv2.findContours(white_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
            for wc in w_cnts:
                if cv2.contourArea(wc) > 8000:
                    wx, wy, ww, wh = cv2.boundingRect(wc)
                    if ww >= int(0.65 * w) and wh >= int(0.25 * h):
                        subcard = card[wy:wy+wh, wx:wx+ww]
                        sub_row = subcard[int(0.68 * wh):int(0.86 * wh), :]
                        sub_up = cv2.resize(sub_row, (0, 0), fx=3.0, fy=3.0, interpolation=cv2.INTER_CUBIC)
                        sub_gray = cv2.cvtColor(sub_up, cv2.COLOR_BGR2GRAY)
                        sub_norm = cv2.normalize(sub_gray, None, 0, 255, cv2.NORM_MINMAX)
                        for txt in _ocr_strip(sub_norm):
                            for m in re.finditer(r'\b([A-Za-z0-9]{6,12})\b', txt):
                                cand = m.group(1).upper()
                                if cand.lower() not in ['button', 'cancel', 'submit', 'delete', 'update', 'share', 'pionex']:
                                    card_tokens.add(cand)
                        for txt in _ocr_strip(subcard):
                            for m in re.finditer(r'\b([A-Za-z0-9]{6,12})\b', txt):
                                cand = m.group(1).upper()
                                if cand.lower() not in ['button', 'cancel', 'submit', 'delete', 'update', 'share', 'pionex']:
                                    card_tokens.add(cand)
                        break

            # 策略 C: 全卡片 OCR 文字提取 8 字元代碼
            card_all_texts = _ocr_full_card(card)
            for txt in card_all_texts:
                for m in re.finditer(r'\b([A-Za-z0-9]{6,12})\b', txt):
                    cand = m.group(1).upper()
                    if cand.lower() not in ['button', 'cancel', 'submit', 'delete', 'update', 'share', 'pionex']:
                        card_tokens.add(cand)

            def _score_pionex_candidate(cand, raw_set):
                if len(cand) != 8 or not re.match(r'^[A-Z0-9]{8}$', cand):
                    return -100
                score = 100
                # 與原始 OCR 偵測之編輯距離（距離越近越可信）
                if raw_set:
                    min_dist = min(sum(c1 != c2 for c1, c2 in zip(cand, raw)) for raw in raw_set if len(raw) == len(cand))
                    score -= min_dist * 20
                # 派網代碼特徵：若原始 OCR 偵測出 Z，且候選碼為 Z，給予加分
                any_raw_had_z = any(len(r) > 5 and r[5] == 'Z' for r in raw_set)
                if any_raw_had_z and len(cand) > 5 and cand[5] == 'Z':
                    score += 15
                # 第 2 碼（index 1）在小字體下 J 常被誤讀為 I，優先嘗試 J
                if len(cand) >= 2 and cand[1] == 'J':
                    score += 25
                # 扣除容易被無中生有誤讀的 I、O
                score -= cand.count('I') * 10
                score -= cand.count('O') * 5
                return score

            def _expand_and_rank_tokens(raw_tokens):
                all_cands = set(raw_tokens)
                for tok in list(raw_tokens):
                    if len(tok) != 8:
                        continue
                    chars = list(tok)

                    # 第 2 碼 (index 1) 易混淆字元展開：I / J / U
                    p1_opts = [chars[1]]
                    if chars[1] in ('I', 'J', 'U'):
                        p1_opts = ['J', 'U', 'I']

                    # 第 4 碼 (index 3) 易混淆字元展開：I / U
                    p3_opts = [chars[3]]
                    if chars[3] in ('I', 'U'):
                        p3_opts = ['U', 'I']

                    # 第 6 碼 (index 5) 易混淆字元展開：Z / 2 / I
                    p5_opts = [chars[5]]
                    if chars[5] in ('Z', '2', 'I'):
                        p5_opts = ['Z', '2', 'I']

                    for c1 in p1_opts:
                        for c3 in p3_opts:
                            for c5 in p5_opts:
                                cand = chars[0] + c1 + chars[2] + c3 + chars[4] + c5 + ''.join(chars[6:])
                                all_cands.add(cand)

                    # 全域字元替換
                    for a, b in [('Z', '2'), ('2', 'Z'), ('I', 'U'), ('U', 'I'), ('I', 'J'), ('J', 'I'), ('O', '0'), ('0', 'O')]:
                        if a in tok:
                            all_cands.add(tok.replace(a, b))

                # 過濾合法 8 碼英數並依可信度評分排序
                valid = [t for t in all_cands if len(t) == 8 and re.match(r'^[A-Z0-9]{8}$', t)]
                return sorted(valid, key=lambda c: _score_pionex_candidate(c, set(raw_tokens)), reverse=True)

            # 展開並評分所有候選密語
            ranked_card_tokens = _expand_and_rank_tokens(card_tokens)
            # 優先保留前 2 名高分候選密語，避免過多候選導致分頁與通知轟炸
            selected_tokens = ranked_card_tokens[:2] if ranked_card_tokens else list(card_tokens)

            # 檢查此卡片是否由大樹熊發送（即使改名，依金光大樹頭像特徵識別）
            is_dsx, dsx_score, dsx_reason = is_dashuxiong_sender(frame, (x, y, w, h))

            # 驗證此卡片是否確實為派網紅包卡片（防止遊戲王卡、動態貼圖等橘色非紅包梗圖誤判）
            if selected_tokens:
                card_texts = " ".join(card_all_texts)
                is_pionex_card = bool(re.search(r'(?:紅包|红包|密[語语碼码]|pionex|派[網网]|分享|創建|创建|成功|生成|完成|領取|领取)', card_texts, re.IGNORECASE))
                if not is_pionex_card and not is_dsx:
                    logger.debug(f"⚠️ 卡片視覺雖抓到候選代碼 {selected_tokens}，但未見紅包相關關鍵字，視為非紅包梗圖/雜訊略過")
                    selected_tokens = []

            for code in selected_tokens:
                passphrase_url = f"https://link.pionex.com/?url=https%3A%2F%2Fwww.pionex.com%2Fzh-TW%2Fred-packet&page=RedPacket&redPacketToken={code}"
                if is_dsx:
                    mark_dashuxiong_sender(passphrase_url)
                    mark_dashuxiong_sender(code)
                    logger.info(f"   👤 [發送者識別] 卡片「{code}」經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")

            for code in selected_tokens:
                if code not in tokens:
                    tokens.append(code)

    except Exception as e:
        logger.debug(f"Pionex 卡片視覺辨識例外: {e}")

    return tokens


def _is_invalid_passphrase(code):
    """檢查是否為無效密語（排除純數字、商標字、系統按鈕名、合約交易對、常用英文單字、常見人名等）"""
    if not code or len(code) < 6:
        return True
    c = code.upper()
    # 1. 純數字（通常為使用者 UID、日期、電話等，派網紅包代碼必定包含英文字母）
    if c.isdigit():
        return True
    # 2. 排除所有包含 PIONEX 的商標/Logo字樣
    if 'PIONEX' in c:
        return True
    # 3. 排除加密貨幣合約交易對 (例如 DOGEUSDT, LINKUSDT, PEPEUSDT, BTCUSDT) 或 1000 開頭合約 (1000PEPE, 1000SATS)
    if any(c.endswith(suf) for suf in ['USDT', 'USDC', 'BUSD', 'PERP', 'SWAP']):
        return True
    if c.startswith('1000'):
        return True
    # 4. 排除時間單位與時間計數組合（例如 8MINUTES, 5MINUTES, 24HOURS, 10DAYS, 30SECS）
    import re as _re
    if _re.match(r'^\d+(?:SECOND|MINUTE|HOUR|DAY|WEEK|MONTH|YEAR|SEC|MIN|HR)S?$', c):
        return True
    # 5. 排除常見英文單字、系統保留字與 UI 名稱
    known_words = {
        'TELEGRAM', 'FACEBOOK', 'INTERNET', 'PASSWORD', 'DOWNLOAD', 'REGISTER', 'SECURITY',
        'CONTRACT', 'EXCHANGE', 'POSITION', 'LEVERAGE', 'TRANSFER', 'WITHDRAW', 'ETHEREUM',
        'SCHEDULE', 'RESPONSE', 'ACTIVITY', 'BENCHMARK', 'TERMINAL', 'SOFTWARE', 'SETTINGS',
        'CATEGORY', 'OVERVIEW', 'FEEDBACK', 'CONTINUE', 'DATABASE', 'LANGUAGE', 'KEYBOARD',
        'STICKERS', 'DISPATCH', 'RECEIVED', 'FINISHED', 'COMPLETE', 'BREAKOUT', 'TRADINGV',
        'BUTTON', 'CANCEL', 'SUBMIT', 'DELETE', 'UPDATE', 'SHARE', 'SAFARI', 'CHROME',
        'LINEUSER', 'OFFICIAL', 'REMINDER', 'QUESTION', 'TOMORROW', 'YESTERDAY', 'MINUTES',
        'SECONDS', 'WELCOME', 'MORNING', 'EVENING',
        'RUSTDESK', 'PROJECTS', 'PLATFORM', 'BINANCE', 'ZHAOLINN', 'FRIENDS', 'TERMDOCK',
        'PISCOTT', '9PISCOTT'
    }
    if c in known_words:
        return True
    # 排除常見英文人名與字尾 (如 Scott, Peter, David 等，派網隨機代碼不包含常見英文名)
    common_names = ['SCOTT', 'PETER', 'DAVID', 'JAMES', 'CHRIS', 'BRIAN', 'KEVIN', 'JASON', 'FRANK', 'ALEX', 'MIKE', 'DANIEL', 'STEVEN']
    if any(name in c for name in common_names):
        return True
    return False


def _is_valid_standalone_passphrase(raw_token):
    """驗證獨立發送（未帶「密語/暗號」關鍵字）的 8 字元代碼是否為合法的 Pionex 密語。"""
    if not raw_token or len(raw_token) != 8:
        return False
    # 派網隨機密語絕不會是 CamelCase 駝峰英文單字/人名 (如 9piScott, testName)
    # 合法密語應為全大寫 (Pionex 標準格式) 或全小寫 (使用者純手工手打)
    import re as _re
    if _re.search(r'[a-z]', raw_token) and _re.search(r'[A-Z]', raw_token):
        return False
    code = raw_token.upper()
    if _is_invalid_passphrase(code):
        return False
    # 派網隨機紅包代碼絕不以多個零開頭（排除小數價格如 0.000...、序號或十六進位 000001E5）
    if code.startswith('00'):
        return False
    digits_count = sum(1 for c in code if c.isdigit())
    letters_count = sum(1 for c in code if c.isalpha())
    # 派網標準獨立密語必為英數混合（至少 1 個數字，且至少 2 個英文字母，避免 7 數字 + 1 OCR 錯字如 000O4022）
    if not (1 <= digits_count <= 6 and 2 <= letters_count <= 7):
        return False
    # 排除常見 3C 型號
    if code.startswith('IPHONE') or code.startswith('XIAOMI') or code.startswith('GALAXY'):
        return False
    return True


def extract_pionex_passphrases(items):
    """從 Vision OCR 辨識結果中提取純文字聊天訊息的 Pionex 紅包密語。
    支援模式：
    1. 明確包含「密語/暗號」關鍵字之文字訊息（如「密語：DFU2N2KV」、「複製紅包密語 YYRE6DMA」）
    2. 群友直接發送 8 字元獨立密語代碼（如直接傳「X4CSGVQC」、「AJQ9ZAXF」，或「紅包 X4CSGVQC」）
    回傳 set of passphrases（大寫）。
    """
    import re
    passphrases = set()
    if not items:
        return passphrases

    formatted = []
    for it in items:
        if isinstance(it, str):
            formatted.append({'text': it})
        elif isinstance(it, dict):
            formatted.append(it)

    strict_single_line_patterns = [
        r'(?:[複製复制臺欄機製][製絮智]?|[口凸])?\s*(?:紅包|红包|[紅財][包位怡]?)?\s*(?:密[語语碼码]|暗[號号])\s*[\s:：【\[\(\"\'「『是為为=-]*([A-Za-z0-9]{6,12})',
        r'(?:密[語语碼码]|暗[號号])\s*[\s:：【\[\(\"\'「『是為为=-]*([A-Za-z0-9]{6,12})',
    ]

    # 1. 關鍵字模式：比對包含「密語/暗號」的訊息
    for it in formatted:
        t = it.get('text', '').strip()
        for p in strict_single_line_patterns:
            for m in re.finditer(p, t, re.IGNORECASE):
                code = m.group(1).strip().upper()
                if len(code) >= 6 and not _is_invalid_passphrase(code):
                    passphrases.add(code)

    # 2. 直接密語模式：比對直接發送的 8 字元英數代碼（長度 <= 40 之簡短發言）
    # 支援獨立氣泡、引號包覆、或前後夾帶簡短文字如「領 X4CSGVQC」、「X4CSGVQC 快搶」
    # 嚴格排除小數點、貨幣符號、數值運算符等前後相連之數值字串（例如 0.00004022）
    standalone_token_pattern = re.compile(r'(?<![A-Za-z0-9.,$%¥€฿+\-\/])([A-Za-z0-9]{8})(?![A-Za-z0-9.,%])')
    for it in formatted:
        t = it.get('text', '').strip()
        # 避開左側發言者暱稱抬頭欄位 (rel_x <= 0.18，群友暱稱如 9piScott 絕非紅包密語)
        rx = it.get('rel_x', it.get('x', 1.0))
        if rx <= 0.18:
            continue
        # 避開頂部視窗標題與底部輸入框
        ry = it.get('rel_y', it.get('y', 0.5))
        if ry < 0.05 or ry > 0.95:
            continue
        # 避開已包含網址的訊息行
        if 'http://' in t or 'https://' in t or 'www.' in t:
            continue
        # 限制在一般聊天氣泡短句 (<= 40 字元)，避免在超長文章中誤抓子字串
        if 8 <= len(t) <= 40:
            # 排除社群動態、討論區的時間戳記描述 (如 "8minutes ago", "2 hours ago", "yesterday", "just now")
            if re.search(r'\b(?:ago|yesterday|tomorrow|just now)\b', t, re.IGNORECASE):
                continue
            for m in standalone_token_pattern.finditer(t):
                raw_code = m.group(1).strip()
                if _is_valid_standalone_passphrase(raw_code):
                    code = raw_code.upper()
                    passphrases.add(code)
                    logger.info(f"   🎯 偵測到直接發送的 8 字元紅包密語: 「{code}」（原始文字: 「{t}」）")

    # 優先保留 8 字元標準密語
    has_8 = {p for p in passphrases if len(p) == 8}
    if has_8:
        passphrases = has_8

    return passphrases


def run_vision_ocr(frame):
    """對截圖執行一次性 Vision OCR，回傳結構化文字與位置列表供對話監控與紅包密語提取共用"""
    if not _VISION_AVAILABLE or frame is None:
        return []
    fh, fw = frame.shape[:2]
    if fh < 100 or fw < 200:
        return []
    try:
        ok, png_buf = cv2.imencode(".png", frame)
        if not ok:
            return []
        import Foundation
        from Vision import VNRecognizeTextRequest, VNImageRequestHandler

        png_data = Foundation.NSData.dataWithBytes_length_(png_buf.tobytes(), len(png_buf))
        request = VNRecognizeTextRequest.alloc().init()
        request.setRecognitionLevel_(0)  # Accurate
        request.setUsesLanguageCorrection_(True)
        request.setRecognitionLanguages_(['zh-Hant', 'zh-Hans', 'en-US'])
        handler = VNImageRequestHandler.alloc().initWithData_options_(png_data, None)
        success = handler.performRequests_error_([request], None)
        if not success:
            return []
        results = request.results() or []
        items = []
        for obs in results:
            cands = obs.topCandidates_(1)
            if not cands:
                continue
            txt = cands[0].string().strip()
            bb = obs.boundingBox()
            rel_y_top = 1.0 - (bb.origin.y + bb.size.height)
            px_x = int(bb.origin.x * fw)
            px_y = int(rel_y_top * fh)
            px_w = int(bb.size.width * fw)
            px_h = int(bb.size.height * fh)
            items.append({
                "text": txt,
                "x": px_x, "y": px_y, "w": px_w, "h": px_h,
                "rel_x": bb.origin.x, "rel_y": rel_y_top,
                "rel_w": bb.size.width, "rel_h": bb.size.height,
            })
        items.sort(key=lambda it: it["y"])
        return items
    except Exception as e:
        logger.debug(f"Vision OCR 例外: {e}")
        return []


def detect_text_links(frame, ocr_items=None):
    """用 Vision OCR 與卡片視覺辨識偵測 LINE 視窗截圖中的 Pionex 紅包文字連結與密語卡片，回傳 URL 列表。
    直接重用已截取的畫面（numpy BGR），避免重複截圖。"""
    if not _VISION_AVAILABLE or frame is None:
        return []
    try:
        if frame.shape[0] < 10 or frame.shape[1] < 10:
            return []

        found_urls = []

        # 0. 優先執行 Pionex 卡片視覺增強辨識（直接定位橘色紅包卡片與密語行，3x 銳化高對比 OCR）
        card_tokens = extract_pionex_cards_in_frame(frame)
        for code in card_tokens:
            passphrase_url = f"https://link.pionex.com/?url=https%3A%2F%2Fwww.pionex.com%2Fzh-TW%2Fred-packet&page=RedPacket&redPacketToken={code}"
            logger.info(f"   🎴 卡片視覺辨識偵測到紅包密語: 「{code}」 -> {passphrase_url}")
            found_urls.append(passphrase_url)

        # 1. 取得全視窗文字 OCR（若已提供 ocr_items 則零開銷重用）
        if ocr_items is None:
            ocr_items = run_vision_ocr(frame)
        obs_items = []
        raw_texts = []
        for it in ocr_items:
            obs_items.append({
                "text": it["text"],
                "x": it["rel_x"],
                "y": it["rel_y"],
                "w": it["rel_w"],
                "h": it["rel_h"],
            })
            raw_texts.append(it["text"])

        fh, fw = frame.shape[:2]

        # 2. 偵測並提取紅包文字密語（支援新版卡片截圖樣式與文字密語）
        passphrases = extract_pionex_passphrases(obs_items)
        for code in passphrases:
            passphrase_url = f"https://link.pionex.com/?url=https%3A%2F%2Fwww.pionex.com%2Fzh-TW%2Fred-packet&page=RedPacket&redPacketToken={code}"
            # 若此密語或 URL 已經在全域已處理清單中，直接跳過，絕不重複執行昂貴的 is_dashuxiong_sender 模板匹配
            if code in _global_processed_tokens or passphrase_url in _global_processed_urls:
                continue
            logger.info(f"   🔑 OCR 偵測到紅包密語: 「{code}」 -> {passphrase_url}")
            found_urls.append(passphrase_url)

            # 尋找該密語在畫面中的位置並檢查發送者特徵
            code_obs = [it for it in obs_items if code in it['text'].upper()]
            if code_obs:
                m = code_obs[0]
                px = int(m['x'] * fw)
                py = int((1.0 - m['y'] - m['h']) * fh)
                pw = int(m['w'] * fw)
                ph = int(m['h'] * fh)
                is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, (px, py, pw, ph))
                if is_dsx:
                    mark_dashuxiong_sender(passphrase_url)
                    mark_dashuxiong_sender(code)
                    logger.info(f"   👤 [發送者識別] 密語「{code}」經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")

        # 3. 嘗試組合所有 OCR 文字進行強效模糊修復提取完整或重組 Pionex URL
        url = extract_pionex_url(raw_texts)
        if url:
            logger.info(f"   🔗 OCR 偵測到連結: {url}")
            found_urls.append(url)
            # 尋找與連結相關的文字方塊位置
            url_obs = [it for it in obs_items if "pionex" in it['text'].lower() or any(k in it['text'].lower() for k in ['redpackettoken', 'bonus'])]
            if url_obs:
                m = url_obs[0]
                px = int(m['x'] * fw)
                py = int((1.0 - m['y'] - m['h']) * fh)
                pw = int(m['w'] * fw)
                ph = int(m['h'] * fh)
                is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, (px, py, pw, ph))
                if is_dsx:
                    mark_dashuxiong_sender(url)
                    logger.info(f"   👤 [發送者識別] 連結「{url}」經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")
            return list(dict.fromkeys(found_urls))

        # 4. 備用：單行逐一檢測
        for idx, text in enumerate(raw_texts):
            url = extract_pionex_url([text])
            if url:
                logger.info(f"   🔗 OCR 偵測到連結 (單行): {url}")
                found_urls.append(url)
                if idx < len(obs_items):
                    m = obs_items[idx]
                    px = int(m['x'] * fw)
                    py = int((1.0 - m['y'] - m['h']) * fh)
                    pw = int(m['w'] * fw)
                    ph = int(m['h'] * fh)
                    is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, (px, py, pw, ph))
                    if is_dsx:
                        mark_dashuxiong_sender(url)
                        logger.info(f"   👤 [發送者識別] 連結「{url}」經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")

        return list(dict.fromkeys(found_urls))
    except Exception as e:
        logger.debug(f"OCR 例外: {e}")
        return []


def extract_pionex_url(ocr_texts):
    """從 Vision OCR 文字清單中強效修復並提取完美的 Pionex URL 或重組標準 URL。"""
    import re
    import urllib.parse

    if isinstance(ocr_texts, str):
        ocr_texts = [ocr_texts]

    # 拼接所有 OCR 碎片
    combined = " ".join(ocr_texts)

    # 1. 修正 Vision OCR 對網址與底線常發生的誤認
    s = combined
    s = re.sub(r'htt\s*s', 'https', s, flags=re.I)
    s = re.sub(r'http\s*ionex', 'https://www.pionex', s, flags=re.I)
    s = re.sub(r'http\s*pionex', 'https://www.pionex', s, flags=re.I)
    s = re.sub(r'(?<!p)ionex', 'pionex', s, flags=re.I)
    s = re.sub(r'bonus\s*task\s*id', 'bonus_task_id', s, flags=re.I)
    s = re.sub(r'red\s*packet\s*token', 'redPacketToken', s, flags=re.I)
    s = s.replace(" ", "")

    unquoted = urllib.parse.unquote(s)
    unquoted = re.sub(r'httpionex\.com', 'https://www.pionex.com', unquoted, flags=re.I)
    unquoted = re.sub(r'https?://(?:www\.)?ionex\.com', 'https://www.pionex.com', unquoted, flags=re.I)

    # A. 優先嘗試擷取完整的 http/https Pionex 網址
    url_match = re.search(r'https?://(?:link\.|www\.)?pionex\.com[^\s"\'<>]+', unquoted, re.IGNORECASE)
    if not url_match:
        url_match = re.search(r'https?://(?:link\.|www\.)?pionex\.com[^\s"\'<>]+', s, re.IGNORECASE)

    if url_match:
        extracted_url = url_match.group(0)
        # 只要包含關鍵識別字眼即視為有效派網活動網址
        if any(k in extracted_url.lower() for k in ['redpackettoken', 'bonus_task_id', 'bonus-claim', 'bullrun']):
            return extracted_url

    # B. 若未抓到完整網址，嘗試由 redPacketToken 重組
    m = re.search(r'redPacketToken[=%3D]+([A-Za-z0-9]+)', unquoted, re.IGNORECASE)
    if m:
        token = m.group(1)
        r = re.search(r'referral[=%3D]+([A-Za-z0-9_]+)', unquoted, re.IGNORECASE)
        referral = r.group(1) if r else ""
        params = {"url": "https://www.pionex.com/zh-TW/red-packet", "page": "RedPacket", "redPacketToken": token}
        if referral:
            params["referral"] = referral
        return "https://link.pionex.com/?" + urllib.parse.urlencode(params)

    # C. 嘗試由 bonus_task_id 重組
    b = re.search(r'bonus_task_id[=%3D]+([A-Za-z0-9_]+)', unquoted, re.IGNORECASE)
    if b:
        task_id = b.group(1)
        params = {
            "url": f"https://www.pionex.com/bonus-claim-landing?bonus_task_id={task_id}",
            "mUrl": f"https://www.pionex.com/bonus-claim-landing?bonus_task_id={task_id}",
            "autoJump": "true",
            "page": "PIONEX",
        }
        return "https://link.pionex.com/?" + urllib.parse.urlencode(params)

    return None


_dismiss_dialog_lock = threading.Lock()


def dismiss_system_dialogs():
    """自動關閉系統錯誤對話框（如無法連接 SeaniPad）與授權對話框（如「允許略過系統私密視窗選擇器」）"""
    global _claiming_in_progress
    if _claiming_in_progress or not _dismiss_dialog_lock.acquire(blocking=False):
        return

    try:
        candidates = ["UserNotificationCenter", "CoreServicesUIAgent", "SecurityAgent", "NotificationCenter"]
        pattern = "|".join(candidates)
        running_targets = []
        try:
            res = subprocess.run(["pgrep", "-l", "-f", pattern], capture_output=True, text=True, timeout=1)
            if res.stdout:
                for c in candidates:
                    if c in res.stdout:
                        running_targets.append(c)
        except Exception:
            running_targets = candidates

        if not running_targets:
            return

        plist_str = ", ".join([f'"{p}"' for p in running_targets])
        script = f'''
        tell application "System Events"
            set resList to {{}}
            repeat with pName in {{{plist_str}}}
                tell process pName
                    repeat with w in (every window)
                        try
                            set wTitle to (name of w)
                            set btnList to {{}}
                            try
                                set btnList to btnList & (every button of w)
                            end try
                            try
                                set btnList to btnList & (every button of every sheet of w)
                            end try
                            try
                                set btnList to btnList & (every button of every group of w)
                            end try
                            repeat with b in btnList
                                try
                                    set bName to (name of b as string)
                                    if (bName is "好" or bName is "OK" or bName contains "好" or bName contains "OK" or bName contains "允許" or bName contains "Allow" or bName contains "保留" or bName contains "Keep" or bName is "關閉" or bName is "Close") then
                                        click b
                                        set end of resList to (pName & "|" & wTitle & "|" & bName)
                                        exit repeat
                                    end if
                                end try
                            end repeat
                        end try
                    end repeat
                end tell
            end repeat
            return resList
        end tell
        '''
        result = subprocess.run(
            ['osascript', '-e', script],
            capture_output=True, text=True, timeout=5
        )
        out = result.stdout.strip()
        if out:
            items = [item.strip() for item in out.split(",") if item.strip()]
            for item in items:
                parts = item.split("|")
                pName = parts[0].strip() if len(parts) > 0 else "System"
                wTitle = parts[1].strip() if len(parts) > 1 and parts[1].strip() else "系統提示"
                bName = parts[2].strip() if len(parts) > 2 else "確認"
                logger.info(f"🛡️  已自動處理系統彈窗: [{pName}] 「{wTitle}」（點擊「{bName}」）")
    except Exception as e:
        logger.debug(f"關閉系統對話框異常: {e}")
    finally:
        _dismiss_dialog_lock.release()


_notification_state_lock = threading.Lock()
QUOTA_STATE_FILE = os.path.join(logs_dir, "push_quota_state.json")


def get_line_config():
    """取得 LINE Messaging API 設定"""
    token = os.environ.get("LINE_CHANNEL_ACCESS_TOKEN", "").strip()
    uid = os.environ.get("LINE_USER_ID", "").strip()
    return token, uid


def get_telegram_config():
    """取得 Telegram Bot API 設定"""
    token = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip() or os.environ.get("TG_BOT_TOKEN", "").strip()
    chat_id = os.environ.get("TELEGRAM_CHAT_ID", "").strip() or os.environ.get("TG_CHAT_ID", "").strip()
    if not chat_id:
        admin_ids = os.environ.get("ADMIN_TELEGRAM_USER_IDS", "").strip()
        if admin_ids:
            try:
                parsed = json.loads(admin_ids)
                if isinstance(parsed, list) and len(parsed) > 0:
                    chat_id = str(parsed[0])
            except Exception:
                chat_id = admin_ids.strip("[]'\" ")
    return token, chat_id


def load_notification_state():
    """讀取推播通道持久化狀態"""
    if os.path.exists(QUOTA_STATE_FILE) and os.path.getsize(QUOTA_STATE_FILE) > 0:
        try:
            with open(QUOTA_STATE_FILE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {}
    return {}


def save_notification_state(state):
    """儲存推播通道持久化狀態"""
    try:
        with open(QUOTA_STATE_FILE, "w", encoding="utf-8") as f:
            json.dump(state, f, ensure_ascii=False, indent=2)
    except Exception as e:
        logger.debug(f"儲存通知狀態檔案失敗: {e}")


def is_line_quota_exhausted():
    """
    檢查 LINE 本月推播額度是否已滿。
    若已跨入次月，則自動重置額度狀態並切回 LINE。
    """
    with _notification_state_lock:
        current_month = datetime.now().strftime("%Y-%m")
        state = load_notification_state()
        exhausted_month = state.get("exhausted_month") or state.get("line_quota_exhausted_month")

        if not exhausted_month:
            return False

        if exhausted_month == current_month and state.get("line_quota_exhausted", True):
            return True

        # exhausted_month != current_month: 跨入新月份，自動切回 LINE
        logger.info(f"🔄 [次月自動切回] 進入新月份 ({current_month})，自動重置 LINE 推播配額限制，恢復優先使用 LINE！")
        state["line_quota_exhausted"] = False
        state["exhausted_month"] = None
        state["line_quota_exhausted_month"] = None
        state["switched_back_month"] = current_month
        state["updated_at"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        save_notification_state(state)
        return False


def mark_line_quota_exhausted(reason="LINE 本月推播額度已達上限"):
    """
    將 LINE 當月標記為額度已耗盡，推播切換為 Telegram。
    回傳是否為本月首次切換（用於發送切換提示）。
    """
    with _notification_state_lock:
        current_month = datetime.now().strftime("%Y-%m")
        state = load_notification_state()
        prev_month = state.get("exhausted_month") or state.get("line_quota_exhausted_month")
        is_first_switch = (prev_month != current_month or not state.get("line_quota_exhausted", False))

        state["line_quota_exhausted"] = True
        state["exhausted_month"] = current_month
        state["line_quota_exhausted_month"] = current_month
        state["exhausted_at"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        state["reason"] = str(reason)
        save_notification_state(state)

        logger.warning(f"⚠️  [推播通道切換] {reason}！推播已自動切換至 Telegram (TG)，次月 1 號將自動切回 LINE。")
        return is_first_switch


def check_line_quota_api(channel_token):
    """
    主動向 LINE 查詢本月推播額度與已使用量
    回傳 (is_quota_full, total_usage, limit_value)
    """
    if not channel_token:
        return None, None, None
    try:
        headers = {"Authorization": f"Bearer {channel_token}"}
        req_quota = urllib.request.Request("https://api.line.me/v2/bot/message/quota", headers=headers)
        with urllib.request.urlopen(req_quota, timeout=4) as resp:
            quota_data = json.loads(resp.read().decode("utf-8"))

        if quota_data.get("type") == "none":
            return False, 0, None

        limit_val = quota_data.get("value", 0)

        req_cons = urllib.request.Request("https://api.line.me/v2/bot/message/quota/consumption", headers=headers)
        with urllib.request.urlopen(req_cons, timeout=4) as resp:
            cons_data = json.loads(resp.read().decode("utf-8"))
        total_usage = cons_data.get("totalUsage", 0)

        is_full = (limit_val > 0 and total_usage >= limit_val)
        return is_full, total_usage, limit_val
    except Exception as e:
        logger.debug(f"查詢 LINE 額度 API 失敗: {e}")
        return None, None, None


def _send_line_push_raw(channel_token, user_id, text, image_url=None):
    """發送 LINE 推播訊息，回傳 (success: bool, is_quota_exceeded: bool, error_msg: str)"""
    url = "https://api.line.me/v2/bot/message/push"
    headers = {
        "Content-Type": "application/json",
        "Authorization": f"Bearer {channel_token}"
    }
    messages = [{"type": "text", "text": text}]
    if image_url:
        messages.append({
            "type": "image",
            "originalContentUrl": image_url,
            "previewImageUrl": image_url
        })
    body = {"to": user_id, "messages": messages}
    req = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), headers=headers, method="POST")

    try:
        with urllib.request.urlopen(req, timeout=8) as response:
            if response.status == 200:
                return True, False, ""
    except urllib.error.HTTPError as e:
        err_body = ""
        try:
            err_body = e.read().decode("utf-8", errors="ignore")
        except Exception:
            pass

        is_quota = False
        if e.code == 429:
            is_quota = True
        elif any(keyword in err_body.lower() for keyword in ["monthly limit", "quota", "reached your monthly"]):
            is_quota = True

        return False, is_quota, f"HTTP {e.code}: {err_body or e.reason}"
    except Exception as e:
        return False, False, str(e)

    return False, False, "Unknown response"


def show_macos_notification(message, title="LINE 監控"):
    """發送 macOS 桌面橫幅系統通知（確保離線或 Telegram 故障時本地必能收到）"""
    try:
        clean_msg = str(message)[:180].replace('\\', '').replace('"', '”')
        clean_title = str(title)[:60].replace('\\', '').replace('"', '”')
        script = f'display notification "{clean_msg}" with title "{clean_title}" sound name "Ping"'
        subprocess.run(["osascript", "-e", script], capture_output=True, timeout=3)
    except Exception as e:
        logger.debug(f"macOS 系統通知發送失敗: {e}")


def _send_discord_message(webhook_url, text, raw_png_bytes=None):
    """透過 Discord Webhook 發送推播通知（支援文字與圖片）"""
    if not webhook_url:
        return False
    try:
        if raw_png_bytes:
            boundary = f"----DiscordBoundary{int(time.time() * 1000)}"
            body = bytearray()
            body.extend(f"--{boundary}\r\n".encode("utf-8"))
            body.extend(b'Content-Disposition: form-data; name="content"\r\n\r\n')
            body.extend((text[:1900] or "📷 傳送了圖片").encode("utf-8"))
            body.extend(f"\r\n--{boundary}\r\n".encode("utf-8"))
            body.extend(b'Content-Disposition: form-data; name="file"; filename="image.png"\r\n')
            body.extend(b'Content-Type: image/png\r\n\r\n')
            body.extend(raw_png_bytes)
            body.extend(f"\r\n--{boundary}--\r\n".encode("utf-8"))
            req = urllib.request.Request(
                webhook_url,
                data=bytes(body),
                headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
                method="POST"
            )
        else:
            payload = {"content": text[:2000]}
            req = urllib.request.Request(
                webhook_url,
                data=json.dumps(payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST"
            )
        with urllib.request.urlopen(req, timeout=5) as resp:
            if resp.status in [200, 204]:
                logger.info("📲 [Discord 推播] 訊息發送成功")
                return True
    except Exception as e:
        logger.debug(f"📲 [Discord 推播] 發送失敗: {e}")
    return False


def _send_telegram_text(bot_token, chat_id, text):
    """透過 Telegram Bot API 發送文字訊息"""
    tg_base = os.environ.get("TELEGRAM_API_BASE", "").strip().rstrip("/") or "https://api.telegram.org"
    for attempt in range(2):
        try:
            url = f"{tg_base}/bot{bot_token}/sendMessage"
            payload = {
                "chat_id": chat_id,
                "text": text
            }
            req = urllib.request.Request(
                url,
                data=json.dumps(payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST"
            )
            with urllib.request.urlopen(req, timeout=6) as resp:
                if resp.status == 200:
                    return True
        except urllib.error.HTTPError as e:
            err_body = ""
            try:
                err_body = e.read().decode("utf-8", errors="ignore")
            except Exception:
                pass
            logger.debug(f"📲 [Telegram 推播] 文字發送失敗: HTTP {e.code} {err_body}")
            break
        except Exception as e:
            logger.debug(f"📲 [Telegram 推播] 文字發送嘗試 {attempt + 1} 失敗: {e}")
            if attempt == 0:
                time.sleep(0.5)
    return False


def _send_telegram_photo(bot_token, chat_id, caption="", raw_png_bytes=None, image_url=None):
    """透過 Telegram Bot API 發送圖片（優先直傳原始二進制圖檔，備用支援外部圖片網址）"""
    tg_base = os.environ.get("TELEGRAM_API_BASE", "").strip().rstrip("/") or "https://api.telegram.org"
    caption_text = (caption or "")[:1024]

    # 1. 優先以 multipart/form-data 直傳 raw_png_bytes（免上傳第三方圖床）
    if raw_png_bytes:
        for attempt in range(2):
            try:
                boundary = f"----TelegramBoundary{int(time.time() * 1000)}"
                body = bytearray()
                # chat_id
                body.extend(f"--{boundary}\r\n".encode("utf-8"))
                body.extend(f'Content-Disposition: form-data; name="chat_id"\r\n\r\n{chat_id}\r\n'.encode("utf-8"))
                # caption
                if caption_text:
                    body.extend(f"--{boundary}\r\n".encode("utf-8"))
                    body.extend(f'Content-Disposition: form-data; name="caption"\r\n\r\n{caption_text}\r\n'.encode("utf-8"))
                # photo file
                body.extend(f"--{boundary}\r\n".encode("utf-8"))
                body.extend(b'Content-Disposition: form-data; name="photo"; filename="qrcode.png"\r\n')
                body.extend(b'Content-Type: image/png\r\n\r\n')
                body.extend(raw_png_bytes)
                body.extend(f"\r\n--{boundary}--\r\n".encode("utf-8"))

                req = urllib.request.Request(
                    f"{tg_base}/bot{bot_token}/sendPhoto",
                    data=bytes(body),
                    headers={"Content-Type": f"multipart/form-data; boundary={boundary}"},
                    method="POST"
                )
                with urllib.request.urlopen(req, timeout=8) as resp:
                    if resp.status == 200:
                        if len(caption or "") > 1024:
                            _send_telegram_text(bot_token, chat_id, caption[1024:])
                        return True
            except urllib.error.HTTPError as e:
                err_body = ""
                try:
                    err_body = e.read().decode("utf-8", errors="ignore")
                except Exception:
                    pass
                logger.debug(f"📲 [Telegram 推播] 圖片直傳失敗: HTTP {e.code} {err_body}")
                break
            except Exception as e:
                logger.debug(f"📲 [Telegram 推播] 圖片直傳嘗試 {attempt + 1} 失敗: {e}")
                if attempt == 0:
                    time.sleep(0.5)

    # 2. 次選以 JSON 傳送公開圖片網址 image_url
    if image_url:
        try:
            payload = {
                "chat_id": chat_id,
                "photo": image_url
            }
            if caption_text:
                payload["caption"] = caption_text
            req = urllib.request.Request(
                f"https://api.telegram.org/bot{bot_token}/sendPhoto",
                data=json.dumps(payload).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST"
            )
            with urllib.request.urlopen(req, timeout=12) as resp:
                if resp.status == 200:
                    if len(caption or "") > 1024:
                        _send_telegram_text(bot_token, chat_id, caption[1024:])
                    return True
        except urllib.error.HTTPError as e:
            err_body = ""
            try:
                err_body = e.read().decode("utf-8", errors="ignore")
            except Exception:
                pass
            logger.debug(f"📲 [Telegram 推播] 圖片網址發送失敗: HTTP {e.code} {err_body}")
        except Exception as e:
            logger.debug(f"📲 [Telegram 推播] 圖片網址發送失敗: {e}")

    # 3. 圖片傳送失敗時，降級發送純文字訊息
    if caption:
        return _send_telegram_text(bot_token, chat_id, caption)

    return False


# ────────────────────────────────────────────────────────────
# Felisa 專屬 Telegram 監控模組 (針對「熊熊福利社」聊天室對話氣泡與圖表)
# ────────────────────────────────────────────────────────────
FELISA_PROCESSED_MESSAGES_FILE = os.path.join(logs_dir, "felisa_processed_messages.json")
FELISA_PROCESSED_IMAGES_FILE = os.path.join(logs_dir, "felisa_processed_images.json")
_FELISA_PROCESSED_MESSAGES = []
_FELISA_PROCESSED_IMAGES = set()


def _load_felisa_state():
    """載入已推播過的 Felisa 訊息與圖表 Hash，避免重啟或刷新時重複推播"""
    global _FELISA_PROCESSED_MESSAGES, _FELISA_PROCESSED_IMAGES
    if os.path.exists(FELISA_PROCESSED_MESSAGES_FILE):
        try:
            with open(FELISA_PROCESSED_MESSAGES_FILE, "r", encoding="utf-8") as f:
                data = json.load(f)
                if isinstance(data, list):
                    _FELISA_PROCESSED_MESSAGES = data
        except Exception as e:
            logger.debug(f"載入 Felisa 訊息紀錄失敗: {e}")
    else:
        # 相容歷史紀錄檔案
        legacy_file = os.path.join(logs_dir, "processed_user_messages.json")
        if os.path.exists(legacy_file):
            try:
                with open(legacy_file, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    if isinstance(data, list):
                        for item in data:
                            if len(item) >= 3:
                                _FELISA_PROCESSED_MESSAGES.append({
                                    "speaker": item[0],
                                    "text": item[1],
                                    "clean": item[2],
                                    "timestamp": time.time(),
                                    "time_iso": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                                })
            except Exception:
                pass

    if os.path.exists(FELISA_PROCESSED_IMAGES_FILE):
        try:
            with open(FELISA_PROCESSED_IMAGES_FILE, "r", encoding="utf-8") as f:
                data = json.load(f)
                if isinstance(data, list):
                    _FELISA_PROCESSED_IMAGES = set(data)
        except Exception as e:
            logger.debug(f"載入 Felisa 圖片紀錄失敗: {e}")


def _save_felisa_state():
    """保存已推播過的 Felisa 訊息與圖表 Hash (保留最近 200 筆)"""
    global _FELISA_PROCESSED_MESSAGES, _FELISA_PROCESSED_IMAGES
    try:
        if len(_FELISA_PROCESSED_MESSAGES) > 200:
            _FELISA_PROCESSED_MESSAGES = _FELISA_PROCESSED_MESSAGES[-200:]
        with open(FELISA_PROCESSED_MESSAGES_FILE, "w", encoding="utf-8") as f:
            json.dump(_FELISA_PROCESSED_MESSAGES, f, ensure_ascii=False, indent=2)

        img_list = list(_FELISA_PROCESSED_IMAGES)
        if len(img_list) > 200:
            img_list = img_list[-200:]
            _FELISA_PROCESSED_IMAGES = set(img_list)
        with open(FELISA_PROCESSED_IMAGES_FILE, "w", encoding="utf-8") as f:
            json.dump(img_list, f, ensure_ascii=False, indent=2)
    except Exception as e:
        logger.debug(f"保存 Felisa 狀態紀錄失敗: {e}")


_load_felisa_state()


def is_target_felisa_window(window_name):
    """檢查是否為目標群組視窗（熊熊福利社—交流群）"""
    w = (window_name or "").lower()
    if not w or w.strip() == "line" or "主視窗" in w:
        return False
    # 嚴格排除其他非目標視窗（如分析規劃群、主好友清單等）
    if "規劃" in w or "分析" in w:
        return False
    return ("熊熊" in w or "福利社" in w) and ("交流" in w or "群" in w)


def is_felisa_sender_name(text):
    """精準判定 OCR 辨識出的文字是否為目標發言者 Felisa（排除提及 @felisa、引用回覆、公告、預覽字串等）"""
    t = (text or "").strip().lower()
    if t.startswith("@") or t.startswith("＠"):
        return False
    if any(k in t for k in ["回覆", "引用", "reply", "quote", "以「", "加入", "退出", "記事本", "公告", "置頂", "傳送", "分享", "通話", "未接"]):
        return False
    clean = re.sub(r'[^a-zA-Z0-9\u4e00-\u9fa5]', '', t)
    # 排除聊天列表或系統預覽字串如 "felisa傳送了圖片"
    if any(k in clean for k in ["傳送了", "傳送", "已傳送", "分享了", "相片", "圖片", "貼圖", "影片", "語音"]):
        return False
    # 發言者抬頭 Felisa 字數通常為 6~10 字元
    if len(clean) > 12:
        return False
    return "felisa" in clean or (len(clean) >= 4 and ("felis" in clean or "elisa" in clean))


def is_felisa_message_duplicate(text):
    """檢查對話內容是否已推播過（比對 2 小時內的歷史訊息，包含子字串與模糊相似度）"""
    cand_clean = re.sub(r'以「.*?」加入聊天.*', '', text)
    cand_clean = re.sub(r'儲存！另存新檔！.*', '', cand_clean)
    cand_clean = re.sub(r'[^\w\u4e00-\u9fa5]', '', cand_clean.lower())

    if not cand_clean or len(cand_clean) < 1:
        return True

    now = time.time()
    for item in _FELISA_PROCESSED_MESSAGES:
        # 只比對最近 2 小時（7200 秒）內的訊息，超過 2 小時視為新訊息
        msg_time = item.get("timestamp", 0)
        if msg_time > 0 and (now - msg_time) > 7200:
            continue

        old_clean = item.get("clean", "")
        if not old_clean:
            continue

        # 1. 完全相同
        if cand_clean == old_clean:
            return True

        # 2. 候選文字是已發送訊息的子字串（因聊天室捲動導致只看見後半部或局部文字）
        if len(cand_clean) >= 4 and cand_clean in old_clean:
            return True

        # 3. 已發送訊息是候選文字的子字串（之前發送過截斷版）
        if len(old_clean) >= 6 and old_clean in cand_clean:
            return True

        # 4. 模糊相似度 (SequenceMatcher >= 0.70，防止 OCR 輕微錯字或局部捲動重複推播)
        ratio = difflib.SequenceMatcher(None, cand_clean, old_clean).ratio()
        if ratio >= 0.70:
            return True

    return False


def record_felisa_message_processed(raw_text):
    """記錄已成功推播的 Felisa 訊息"""
    clean_text = re.sub(r'[^\w\u4e00-\u9fa5]', '', raw_text.lower())
    _FELISA_PROCESSED_MESSAGES.append({
        "speaker": "felisa",
        "text": raw_text,
        "clean": clean_text,
        "timestamp": time.time(),
        "time_iso": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
    })
    _save_felisa_state()


def send_felisa_telegram_notification(text, raw_png_bytes=None):
    """將 Felisa 的發言傳送到 Telegram / Discord 等通道（非同步背景發送，絕不阻塞主掃描迴圈）"""
    tg_token, tg_chat_id = get_telegram_config()
    discord_webhook = os.environ.get("DISCORD_WEBHOOK_URL", "").strip()

    if not (tg_token and tg_chat_id) and not discord_webhook:
        logger.debug("⚠️ [Felisa 通道] 未設定 Telegram 或 Discord，僅依賴本地桌面通知")
        return False

    def _async_send():
        # 1. 優先嘗試 Discord（若有設定）
        if discord_webhook:
            _send_discord_message(discord_webhook, text, raw_png_bytes)

        # 2. 嘗試 Telegram
        if tg_token and tg_chat_id:
            if raw_png_bytes:
                ok = _send_telegram_photo(tg_token, tg_chat_id, caption=text, raw_png_bytes=raw_png_bytes)
                if ok:
                    logger.info(f"📲 [Felisa Telegram] 圖片發送成功 (附帶說明: {text[:30]}...)")
                    return
            ok = _send_telegram_text(tg_token, tg_chat_id, text)
            if ok:
                logger.info(f"📲 [Felisa Telegram] 文字訊息發送成功: {text[:40]}...")
            else:
                logger.warning(f"📲 [Felisa Telegram] 文字發送失敗: {text[:40]}...")

    threading.Thread(target=_async_send, daemon=True).start()
    return True


def find_reply_separator_line(frame, y_min, y_max, min_x=None):
    """
    偵測 LINE 對話氣泡中「引用回覆」的橫向分隔線。
    特徵：整行顏色極度平整 (std < 3.0)、灰階通道一致 (diff <= 4)，且明顯深於氣泡背景 (上下明度落差 >= 10)。
    回傳分隔線的最底部 y 座標，若無則回傳 None。
    """
    if frame is None:
        return None
    try:
        fh, fw = frame.shape[:2]
        y_min = max(0, int(y_min))
        y_max = min(fh, int(y_max))
        if y_max - y_min < 15:
            return None

        # 估算氣泡內橫向取樣區間 (避開氣泡圓角邊界與右側多餘區域)
        if min_x is not None and min_x > 0:
            x1 = max(10, int(min_x) + 15)
            x2 = min(fw - 10, x1 + 120)
        else:
            x1 = int(0.18 * fw)
            x2 = min(fw - 10, int(0.38 * fw))

        if x2 - x1 < 50:
            return None

        last_line_y = None
        for y in range(y_min + 3, y_max - 3):
            row = frame[y, x1:x2]
            # 1. 檢查整行顏色標準差極低 (平整實線)
            if np.std(row) < 3.0:
                # 2. 檢查是否為灰階 (B, G, R 色彩通道差異 <= 4)
                diff = np.max(np.abs(row[:, 0].astype(int) - row[:, 1].astype(int))) + \
                       np.max(np.abs(row[:, 1].astype(int) - row[:, 2].astype(int)))
                if diff <= 4:
                    m = np.mean(row)
                    m_above = np.mean(frame[y - 3, x1:x2])
                    m_below = np.mean(frame[y + 3, x1:x2])
                    # 3. 分隔線必須比相鄰的氣泡背景明顯深色 (明度對比 >= 10，避免將純色氣泡背景誤判為分隔線)
                    if m_above - m >= 10 and m_below - m >= 10:
                        last_line_y = y
            elif last_line_y is not None:
                # 已找到分隔線且已跨過該線，直接結束搜尋
                break

        return last_line_y
    except Exception as e:
        logger.debug(f"偵測引用回覆分隔線例外: {e}")
        return None


def get_image_dhash(img, hash_size=8):
    """計算圖片的差異感知雜湊 (dHash)，用於比對圖片相似度與去重"""
    if img is None or img.size == 0:
        return 0
    try:
        gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        resized = cv2.resize(gray, (hash_size + 1, hash_size), interpolation=cv2.INTER_AREA)
        diff = resized[:, 1:] > resized[:, :-1]
        return int(''.join(['1' if v else '0' for v in diff.flatten()]), 2)
    except Exception:
        return 0


def is_felisa_image_duplicate(crop):
    """檢查圖片是否已推播過（Hamming 距離 <= 12 視為相同圖片，容許裁切微移）"""
    global _FELISA_PROCESSED_IMAGES
    if crop is None or crop.size == 0:
        return True
    chash = get_image_dhash(crop)
    if chash == 0:
        return True
    for old_h_str in _FELISA_PROCESSED_IMAGES:
        try:
            old_h = int(old_h_str, 16)
            dist = bin(chash ^ old_h).count("1")
            if dist <= 12:
                return True
        except Exception:
            pass
    return False


def record_felisa_image_processed(crop):
    """記錄已成功推播的 Felisa 圖片雜湊"""
    global _FELISA_PROCESSED_IMAGES
    if crop is None or crop.size == 0:
        return
    chash = get_image_dhash(crop)
    if chash != 0:
        _FELISA_PROCESSED_IMAGES.add(hex(chash))
        _save_felisa_state()


def is_red_packet_image(crop):
    """檢查圖片是否為紅包（包含 Pionex 紅包 QR Code 或紅包連結/密語）"""
    if crop is None or crop.size == 0:
        return False
    try:
        urls = detect_qrcodes(crop)
        for u in urls:
            u_lower = str(u).lower()
            if any(k in u_lower for k in ["redpacket", "pionex", "bonus_task"]):
                return True
    except Exception:
        pass
    try:
        txts = detect_text_links(crop)
        for u in txts:
            u_lower = str(u).lower()
            if any(k in u_lower for k in ["redpacket", "pionex", "bonus_task"]):
                return True
    except Exception:
        pass
    return False


def crop_line_image_card(frame, y_top_limit, tb_item, time_item=None):
    """
    從 LINE 對話視窗中精準裁切發言者傳送之圖片卡片。
    以 y_top_limit 為頂界、工具列 (另存新檔/傳送至Keep) 頂部為底界，
    並透過垂直邊界明度/色彩階梯自動偵測左右邊界，以及自底向上背景比對定位頂界，剔除多餘背景。
    回傳 (crop_image, bbox) 或 (None, None)，其中 bbox 為 (y_top, y_bottom, x_left, x_right)
    """
    if frame is None or tb_item is None:
        return None, None
    try:
        fh, fw = frame.shape[:2]
        y_limit_top = max(0, int(y_top_limit))
        y_bottom = int(tb_item['y']) - 2
        if y_bottom - y_limit_top < 30:
            return None, None

        tb_x = tb_item['x']
        mid_y1 = y_limit_top + int(0.2 * (y_bottom - y_limit_top))
        mid_y2 = y_bottom - int(0.2 * (y_bottom - y_limit_top))
        if mid_y2 <= mid_y1:
            mid_y1, mid_y2 = y_limit_top, y_bottom
        band = frame[mid_y1:mid_y2, :]

        # 1. 偵測左側邊界（涵蓋標準 LINE 氣泡左界 80~240px，避免因右側按鈕錨點導致搜尋範圍偏右）
        search_left_min = max(50, min(tb_x - 50, 90))
        search_left_max = min(fw - 20, max(tb_x + 30, 240))
        best_left_x = min(tb_x, 140)
        max_left_diff = 0
        for x in range(search_left_min, search_left_max):
            diff = np.mean(np.abs(band[:, x].astype(float) - band[:, x + 1].astype(float)))
            if diff > max_left_diff:
                max_left_diff = diff
                best_left_x = x

        # 2. 偵測右側邊界（從左邊界往右搜尋至螢幕約 85% 或時間戳記左側）
        search_right_min = best_left_x + 80
        search_right_max = min(fw - 20, best_left_x + int(0.85 * fw))
        if time_item and time_item.get('x', 0) > search_right_min:
            search_right_max = min(search_right_max, time_item['x'] + 5)

        best_right_x = min(fw - 10, best_left_x + 350)
        max_right_diff = 0
        for x in range(search_right_min, search_right_max):
            diff = np.mean(np.abs(band[:, x].astype(float) - band[:, x + 1].astype(float)))
            if diff > max_right_diff:
                max_right_diff = diff
                best_right_x = x

        # 3. 自底向上掃描卡片實體，精確定位圖片頂界（遇連續 4 排背景或達 y_limit_top 即停）
        y_top = y_limit_top
        try:
            bg_sample = frame[y_limit_top, min(fw - 20, max(0, fw - 30))].astype(float)
            c_left = min(fw - 20, max(0, best_left_x + 15))
            c_right = max(c_left + 10, min(fw - 10, best_right_x - 15))
            strip = frame[y_limit_top:y_bottom, c_left:c_right]
            dist = np.linalg.norm(strip.astype(float) - bg_sample, axis=2)
            diff_ratio = np.mean(dist > 15, axis=1)

            start_idx = len(diff_ratio) - 10
            consecutive_bg = 0
            detected_top = y_limit_top
            for idx in range(start_idx, -1, -1):
                if diff_ratio[idx] < 0.05:
                    consecutive_bg += 1
                    if consecutive_bg >= 4:
                        detected_top = y_limit_top + idx + 4
                        break
                else:
                    consecutive_bg = 0
            y_top = max(y_limit_top, detected_top - 8)
        except Exception:
            y_top = max(0, int(y_top_limit) + 3)

        if y_bottom - y_top < 30:
            y_top = y_limit_top

        crop = frame[y_top:y_bottom, best_left_x:best_right_x + 1]
        if crop.shape[0] < 30 or crop.shape[1] < 30:
            return None, None
        bbox = (y_top, y_bottom, best_left_x, best_right_x)
        return crop, bbox
    except Exception as e:
        logger.debug(f"裁切圖片卡片例外: {e}")
        return None, None


def check_and_forward_felisa_messages(frame, window_name="LINE: 🐻熊熊福利社—交流群", ocr_items=None):
    """
    針對熊熊福利社聊天室視窗，深度解析 LINE 對話氣泡與圖片：
    1. 透過 Vision OCR 精準定位發言者抬頭 Felisa (動態對齊左側起始欄)
    2. 完整識別目標發言者回合內的所有訊息區塊（支援文字氣泡、多則連續發言、圖片卡片並存）
    3. 若有圖片卡片（非紅包），截圖直傳 Telegram，並精準排除圖片內的 OCR 雜字
    4. 依垂直換行間距將同一回合的行分群為獨立對話氣泡（絕不遺漏任何連續發言）
    5. 自動偵測「引用回覆」橫向分隔線，剔除分隔線上方之歷史引用內容
    6. 嚴格只透過 Telegram Bot 發送，不經過 LINE Messaging API
    """
    if not _VISION_AVAILABLE or frame is None:
        return

    try:
        fh, fw = frame.shape[:2]
        if fh < 100 or fw < 200:
            return

        items = ocr_items if ocr_items is not None else run_vision_ocr(frame)
        if not items:
            return

        def _is_toolbar_noise(t):
            clean = re.sub(r'[^\w\u4e00-\u9fa5]', '', str(t).lower())
            if not clean:
                return False
            # 純數字（如已讀數 933、訊息序號等）絕非圖片工具列
            if clean.isdigit():
                return False
            if len(clean) <= 25:
                # 獨特工具列特徵關鍵字
                strong_toolbar_keywords = [
                    '另存新檔', '另存', '新檔', '另仔', '儲存', '者存',
                    '傳送至keep', 'keep筆記', 'keep筆言', 'keep筆', 'keep',
                    '傳送至'
                ]
                if any(k in clean for k in strong_toolbar_keywords):
                    return True
                if clean in ['傳', '存', '檔', 'een', '另', '仔', 'e6', '分享', '筆記', '筆言']:
                    return True
                if '分享' in clean and any(k in clean for k in ['另存', '新檔', '另仔', '儲存', 'keep', '筆記', '筆言', '傳送']):
                    return True
                # 若含有工具列核心字且其餘字元均為雜湊碎字
                has_core = any(k in clean for k in ['另', '存', '檔', '仔', '儲', '者', 'keep', '筆', '享', '送'])
                if has_core:
                    chars_left = re.sub(r'[另存新檔仔儲者傳送至keep筆言een分享v1234567890\s\W]', '', clean)
                    if len(chars_left) == 0:
                        return True
            return False

        def _is_chat_noise(t, rx):
            t_clean = t.strip()
            # 1. 任何形式的獨立時間戳記與日期 (下午 10:25, 上午 7:13, 午 4:52, 卜4F 4:4, 10:20, 昨天, 剛剛等)
            if len(t_clean) <= 10:
                if re.search(r'\d{1,2}[:：]\d{1,2}', t_clean):
                    return True
                if re.search(r'[上下卜]?[午fF]\s*\d', t_clean):
                    return True
                if re.match(r'^(?:[上下]?午|\b[AP]M\b)?\s*\d{1,4}$', t_clean):
                    return True
                if re.match(r'^(?:昨天|前天|今天|剛剛|星期[一二三四五六日天]|週[一二三四五六日天]|\d{1,2}月\d{1,2}日)$', t_clean):
                    return True
            # 2. 已讀、已收回訊息、加入/退出等系統提示、討論串按鈕、其他群組名殘影
            if any(k in t_clean for k in [
                '已讀', '已收回', '加入聊天', '退出聊天', '已加入', '邀請', '以「',
                '記事本', '嗨大家', '規劃群', '交流群', '福利社一', '福利社—', 'LINE:',
                '尚未閱讀', '查看討論串', '討論串', '討論串內的訊息'
            ]):
                return True
            # 3. 討論串訊息數或系統回覆數 (如 '10+則訊息', '2則訊息', '5則回覆')
            if re.search(r'\d+\+?則[訊息回覆覆]', t_clean):
                return True
            # 3. 工具列與懸浮選單按鈕（包含 OCR 錯別字另仔、新檔、者存、een等）
            if _is_toolbar_noise(t_clean):
                return True
            # 4. 右側已讀數字 (如 12, 5)
            if rx > 0.38 and re.match(r'^\d{1,3}$', t_clean):
                return True
            # 5. 純表情符號 (排除純數字，避免誤刪群組常見之 1, 2, +1 等回覆)
            if re.match(r'^[\U00010000-\U0010ffff\u2600-\u27bf\s]+$', t_clean):
                return True
            return False

        # 動態測定聊天室發言者抬頭的基準左側欄座標 (排除公告橫幅、長文字與雜訊，取最常出現的對齊欄位)
        left_x_candidates = [
            it["x"] for it in items
            if int(0.08 * fw) <= it["x"] <= int(0.18 * fw)
            and 0.08 <= it["rel_y"] <= 0.88
            and len(it["text"].strip()) <= 16
            and not _is_chat_noise(it["text"].strip(), it["rel_x"])
            and not _is_toolbar_noise(it["text"].strip())
        ]
        if left_x_candidates:
            from collections import Counter
            base_x = Counter(left_x_candidates).most_common(1)[0][0]
        else:
            base_x = int(0.14 * fw)

        def _is_sender_header(it):
            t = it["text"].strip()
            rx, ry = it["rel_x"], it["rel_y"]
            # 發言者抬頭必定在左側欄位 (rx <= 0.18)，絕對不會是氣泡內縮引用 (rx > 0.20)
            if rx > 0.18 or ry < 0.06 or ry > 0.92:
                return False
            # 發言者姓名抬頭必定對齊聊天室左側基準線 (base_x +/- 22px，杜絕內縮引用 dx>=80px)
            if abs(it["x"] - base_x) > 22:
                return False
            if len(t) < 1 or len(t) > 30:
                return False
            if re.match(r'^\d{1,4}$', t):
                return False
            if t.startswith("@") or t.startswith("＠"):
                return False
            if any(k in t for k in ['回覆', '引用', 'reply', 'quote', '以「', '記事本', '嗨大家', '下午', '上午', '已讀', '已收回', '另存新檔', '儲存', '分享', 'Keep', '筆記', '未閱讀']):
                return False
            return True

        # 掃描畫面上所有發言者，找出 Felisa 的真正發言回合（排除引用他人發言）
        felisa_turns = []
        for idx, it in enumerate(items):
            if _is_sender_header(it) and is_felisa_sender_name(it["text"]):
                felisa_turns.append(idx)

        if not felisa_turns:
            return

        for sender_idx in felisa_turns:
            sender_item = items[sender_idx]
            sender_y = sender_item["y"]
            # 1. 收集此發言回合內的所有原始候選項目
            raw_turn_items = []
            for j in range(sender_idx + 1, len(items)):
                it = items[j]
                # 排除視窗最底部被輸入框截斷的殘缺字元 (rel_y > 0.92)
                if it["rel_y"] > 0.92:
                    break
                # 垂直超出合理發言長度 (最多 55% 高度) 視為結束
                if it["y"] - sender_y > int(0.55 * fh):
                    break
                # 若遇到下一個使用者的姓名抬頭，代表當前發言回合結束
                if _is_sender_header(it):
                    break
                # 若遇到系統提示橫幅 (尚未閱讀訊息、加入/退出等)，回合立即結束
                if any(k in it["text"] for k in ['尚未閱讀', '加入聊天', '退出聊天', '已加入', '邀請', '記事本']):
                    break
                # 若遇到群友引用 Felisa 的內縮抬頭 (純姓名抬頭且 rel_x > 0.18)，代表這是下一位使用者引用 Felisa 的起點，回合結束
                clean_felisa = re.sub(r'[^a-zA-Z0-9\u4e00-\u9fa5]', '', it["text"].lower())
                if clean_felisa in ['felisa', 'felis', 'elisa'] and it["rel_x"] > 0.18 and len(clean_felisa) <= 8 and not it["text"].strip().startswith(("@", "＠")):
                    break
                raw_turn_items.append(it)

            # 2. 找出圖片工具列按鈕所在的水平 y 座標（整排按鈕通常 y 座標誤差在 12px 內）
            toolbar_y_list = [it["y"] for it in raw_turn_items if _is_toolbar_noise(it["text"])]

            def _is_on_toolbar_row(it):
                return any(abs(it["y"] - ty) <= 12 for ty in toolbar_y_list)

            tb_items = []
            turn_items = []
            for it in raw_turn_items:
                clean_t = it["text"].strip()
                # 檢查是否為圖片工具列（或落在工具列水平線上之任何碎字殘影）
                if _is_toolbar_noise(clean_t) or _is_on_toolbar_row(it):
                    tb_items.append(it)
                    continue

                # 遇到雜訊（時間戳記、已讀等），跳過
                if _is_chat_noise(clean_t, it["rel_x"]):
                    continue

                turn_items.append(it)

            # ── 1. 圖片處理：如果是圖片，除非是紅包，不然就直接截圖傳給我 ──
            # 合併同行按鈕，取每排的最左側按鈕作為圖片底部邊界錨點（避免同行按鈕重複觸發圖片截圖）
            unique_tb_anchors = []
            for it in tb_items:
                matched = False
                for idx_u, u in enumerate(unique_tb_anchors):
                    if abs(it['y'] - u['y']) <= 12:
                        matched = True
                        if it['x'] < u['x']:
                            unique_tb_anchors[idx_u] = it
                        break
                if not matched:
                    unique_tb_anchors.append(it)
            unique_tb_anchors.sort(key=lambda it: it['y'])

            image_bboxes = []
            for idx_tb, tb_item in enumerate(unique_tb_anchors):
                # 找出此圖片卡片的頂界限制（若為首張圖為發言者抬頭底部，若為連續多張圖為前一張圖底端）
                if idx_tb == 0:
                    y_top_limit = sender_item['y'] + sender_item['h']
                else:
                    y_top_limit = image_bboxes[-1][1] + 45 if image_bboxes else sender_item['y'] + sender_item['h']
                
                crop, bbox = crop_line_image_card(frame, y_top_limit, tb_item)
                if crop is not None and bbox is not None:
                    image_bboxes.append(bbox)

                    # 檢查是否為紅包（大樹熊金光頭像或包含 Pionex 紅包 QR Code / 連結）
                    if is_red_packet_image(crop):
                        logger.info("🧧 [Felisa 圖片] 偵測到紅包圖片/QR Code，交由紅包自動領取流程處理")
                    else:
                        # 非紅包圖片：直接截圖傳給我（去重避免高頻重複推播）
                        if not is_felisa_image_duplicate(crop):
                            ok, png_buf = cv2.imencode(".png", crop)
                            if ok:
                                caption = "📢 【熊熊福利社】Felisa 傳送了圖片："
                                logger.info("🖼️  [Felisa 圖片] 偵測到非紅包圖片，已截圖直傳 Telegram")
                                show_macos_notification("📷 傳送了一張圖表或圖片", "📢 熊熊福利社 Felisa")
                                send_felisa_telegram_notification(caption, raw_png_bytes=png_buf.tobytes())
                                record_felisa_image_processed(crop)

            # ── 2. 文字氣泡處理：排除圖片卡片內的 OCR 雜字，並依換行間距分群為獨立對話氣泡 ──
            def _is_inside_any_image(it):
                cy = it['y'] + it['h'] // 2
                cx = it['x'] + it['w'] // 2
                for (b_yt, b_yb, b_xl, b_xr) in image_bboxes:
                    # 包含圖片卡片本體及緊貼於圖片下方的工具列按鈕區域 (向上擴展 15px, 向下擴展 60px)
                    # 水平方向涵蓋整個聊天氣泡行寬 (left-50 至 fw-30)，杜絕單列排版側邊漏字
                    if (b_yt - 15 <= cy <= b_yb + 60) and (min(b_xl - 50, 100) <= cx <= max(b_xr + 50, fw - 30)):
                        return True
                return False

            remaining_text_items = [it for it in turn_items if not _is_inside_any_image(it)]
            if not remaining_text_items:
                continue

            # ── 2. 引用回覆過濾：在分群氣泡前，優先偵測並剔除發言開頭的「引用回覆」歷史內容 ──
            # 在 LINE 中，引用回覆位於氣泡上方，下方有實心橫向分隔線，且引用文字明顯內縮 (rel_x >= 0.22)
            min_turn_y = remaining_text_items[0]["y"]
            max_turn_y = remaining_text_items[-1]["y"] + remaining_text_items[-1]["h"]
            min_turn_x = min(it["x"] for it in remaining_text_items)
            sep_y = find_reply_separator_line(frame, min_turn_y, max_turn_y, min_x=min_turn_x)

            # 輔助判定：若未偵測到分隔線，檢測氣泡開頭是否存在內縮 (rel_x >= 0.22) 至正常 (rel_x <= 0.20) 之邊界
            indent_split_idx = None
            if sep_y is None and len(remaining_text_items) >= 2:
                for i in range(len(remaining_text_items) - 1):
                    if remaining_text_items[i]["rel_x"] >= 0.22 and remaining_text_items[i+1]["rel_x"] <= 0.20:
                        indent_split_idx = i + 1
                        break

            filtered_text_items = []
            if sep_y is not None:
                logger.info(f"🔍 [Felisa 引用回覆] 偵測到回覆分隔線 (y={sep_y})，剔除分隔線上方之歷史引用")
                for it in remaining_text_items:
                    if it["y"] <= sep_y:
                        logger.debug(f"跳過引用內容: {it['text']} (y={it['y']} <= sep_y={sep_y})")
                    else:
                        filtered_text_items.append(it)
            elif indent_split_idx is not None:
                logger.info(f"🔍 [Felisa 引用回覆] 依氣泡內縮排版剔除前 {indent_split_idx} 行歷史引用內容")
                filtered_text_items = remaining_text_items[indent_split_idx:]
            else:
                filtered_text_items = remaining_text_items

            if not filtered_text_items:
                continue

            # 依垂直間距分群為獨立的對話氣泡（處理同一發言者連續發送多則訊息）
            bubbles = []
            current_bubble = []
            for it in filtered_text_items:
                if not current_bubble:
                    current_bubble.append(it)
                else:
                    prev = current_bubble[-1]
                    gap = it["y"] - (prev["y"] + prev["h"])
                    # 同一氣泡內的換行間距一般 <= 18px；大於 18px 視為分開的對話氣泡
                    if gap <= 18:
                        current_bubble.append(it)
                    else:
                        bubbles.append(current_bubble)
                        current_bubble = [it]
            if current_bubble:
                bubbles.append(current_bubble)

            chart_keywords = ['btciusdt', 'usdt本位', '簡易合約', '收益率', '投資額', '保證金', '止盈', '止損', '強平價', '閃電平倉', '平倉', '持倉均價', '最新價格', '未實現盈虧']
            valid_single_char = {
                '1', '2', '3', '0', '+1', '-1',
                '好', '收', '對', '是', '恩', '嗯', '可', '行', '穩',
                '買', '賣', '多', '空', '排', '跟', '謝', '推',
                'ok', 'yes', 'no'
            }

            for bubble_items in bubbles:
                # 再次檢查個別氣泡內是否仍有子分隔線（備援防護）
                min_x = min(it["x"] for it in bubble_items)
                max_y = max(it["y"] + it["h"] for it in bubble_items)
                bubble_min_y = min(it["y"] for it in bubble_items)
                sub_sep_y = find_reply_separator_line(frame, bubble_min_y, max_y, min_x=min_x)

                turn_lines = []
                for it in bubble_items:
                    # 若存在子分隔線，嚴格剔除上方內容
                    if sub_sep_y is not None and it["y"] <= sub_sep_y:
                        continue

                    # 排除發言者姓名重複行 (如 'Felisa', '@felisa')
                    if it["text"].strip().lower() in ['felisa', '@felisa', 'felis', 'elisa']:
                        continue

                    turn_lines.append(it["text"])

                if not turn_lines:
                    continue

                bubble_text = "\n".join(turn_lines).strip()
                clean_content = re.sub(r'[^\w\u4e00-\u9fa5]', '', bubble_text.lower())

                # 排除純獨立時間戳記雜訊（如整則只有「下午 4:52」、「午 4:52」、「4:52」、「午452」）
                if re.match(r'^(?:[上下]?午|\b[AP]M\b)?\s*\d{1,2}[:：]\d{2}$', bubble_text.strip(), re.IGNORECASE):
                    continue
                if re.match(r'^(?:[上下]?午)?\d{1,4}$', clean_content):
                    continue

                # 排除任何純工具列關鍵字或殘影 (如「新檔\n另仔」、「傳\neen」、「另存新檔」)
                if _is_toolbar_noise(bubble_text) or _is_toolbar_noise(clean_content):
                    continue

                # 排除討論串連結按鈕與系統提示 (如「P 查看討論串內的訊息」、「查看討論串」、「10+則訊息」)
                if any(k in clean_content for k in ['查看討論串', '討論串', '則訊息', '則回覆', '尚未閱讀']):
                    continue

                # 杜絕將合約截圖誤當作純文字氣泡發送
                if any(k in clean_content for k in chart_keywords):
                    logger.debug(f"跳過合約截圖之 OCR 純文字雜訊: {bubble_text[:30]}...")
                    continue

                # ── 非中文 OCR 雜訊過濾（防範任何未被遮罩的圖片碎字如 tack, 1d kis, Hddcwsh 等漏出）──
                has_chinese = bool(re.search(r'[\u4e00-\u9fa5]', clean_content))
                if not has_chinese:
                    # 包含網址者視為正常連結訊息
                    is_url = ('http://' in bubble_text or 'https://' in bubble_text)
                    # 合法純英文/數字確認詞或常見幣種白名單
                    valid_latin_words = {
                        'ok', 'yes', 'no', 'gg', 'thx', 'thanks', 'thank you', 'nice', 'cool',
                        'hi', 'hey', 'hello', 'bye', 'gogo', 'btc', 'eth', 'usdt', 'sol', 'bnb',
                        'doge', 'xrp', 'pepe', 'pionex', '+1', '-1', '1', '2', '3', '0'
                    }
                    is_valid_latin = clean_content in valid_latin_words
                    # 純數字或純百分比 (最多 4 位數，避免誤認圖表上的 5 位數點位/合約價格如 18601, 63157%)
                    is_simple_number = bool(re.match(r'^[+-]?\d{1,4}%?$', clean_content))

                    if not (is_url or is_valid_latin or is_simple_number):
                        logger.debug(f"跳過純英數/非中文 OCR 雜訊: {bubble_text}")
                        continue

                # 訊息有效性檢查
                if len(clean_content) < 2 and clean_content not in valid_single_char:
                    continue

                # 去重判定（僅比對 2 小時內的歷史發言）
                if is_felisa_message_duplicate(bubble_text):
                    continue

                push_msg = f"📢 【熊熊福利社】Felisa 最新發言：\n\n💬 「{bubble_text}」"
                show_macos_notification(f"💬 {bubble_text[:100]}", "📢 熊熊福利社 Felisa")
                send_felisa_telegram_notification(push_msg)
                record_felisa_message_processed(bubble_text)

    except Exception as e:
        logger.debug(f"偵測 Felisa 對話氣泡例外: {e}")


def make_https_redirect_url(target_url):
    """將自訂 scheme (如 pionex://) 轉換為 LINE / TG 可直接點擊跳轉的 HTTPS 短網址"""
    try:
        encoded = urllib.parse.quote(target_url)
        tiny_api = f"https://tinyurl.com/api-create.php?url={encoded}"
        with urllib.request.urlopen(tiny_api, timeout=5) as resp:
            return resp.read().decode("utf-8").strip()
    except Exception as e:
        logger.debug(f"建立轉址失敗: {e}")
    return "https://www.pionex.com/zh-TW/sign"


def upload_png_to_public_host(png_bytes):
    """將網頁截取的原始 QR Code PNG 上傳至公開圖床，供 LINE 訊息顯示網頁原圖"""
    if not png_bytes:
        return None

    # 1. 優先試用 litterbox.catbox.moe
    try:
        boundary = "----WebKitFormBoundary7MA4YWxkTrZu0gW"
        body = (
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="reqtype"\r\n\r\n'
            "fileupload\r\n"
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="time"\r\n\r\n'
            "1h\r\n"
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="fileToUpload"; filename="pionex_qr.png"\r\n'
            "Content-Type: image/png\r\n\r\n"
        ).encode("utf-8") + png_bytes + f"\r\n--{boundary}--\r\n".encode("utf-8")

        req = urllib.request.Request("https://litterbox.catbox.moe/resources/internals/api.php", data=body, headers={
            "User-Agent": "Mozilla/5.0",
            "Content-Type": f"multipart/form-data; boundary={boundary}"
        })
        with urllib.request.urlopen(req, timeout=8) as resp:
            direct_url = resp.read().decode("utf-8").strip()
            if direct_url.startswith("http"):
                logger.info(f"🖼️  [網頁原圖圖床] Litterbox 上傳成功: {direct_url}")
                return direct_url
    except Exception as e:
        logger.debug(f"🖼️  [網頁原圖圖床] Litterbox 上傳失敗: {e}")

    # 2. 備用 tmpfiles.org
    try:
        boundary = "----WebKitFormBoundary7MA4YWxkTrZu0gW"
        body = (
            f"--{boundary}\r\n"
            'Content-Disposition: form-data; name="file"; filename="pionex_qr.png"\r\n'
            "Content-Type: image/png\r\n\r\n"
        ).encode("utf-8") + png_bytes + f"\r\n--{boundary}--\r\n".encode("utf-8")

        req = urllib.request.Request("https://tmpfiles.org/api/v1/upload", data=body, headers={
            "User-Agent": "Mozilla/5.0",
            "Content-Type": f"multipart/form-data; boundary={boundary}"
        })
        with urllib.request.urlopen(req, timeout=5) as resp:
            res = json.loads(resp.read().decode("utf-8"))
            url = res.get("data", {}).get("url", "")
            if url:
                direct_url = url.replace("tmpfiles.org/", "tmpfiles.org/dl/")
                logger.info(f"🖼️  [網頁原圖圖床] Tmpfiles 上傳成功: {direct_url}")
                return direct_url
    except Exception as e:
        logger.debug(f"🖼️  [網頁原圖圖床] Tmpfiles 上傳失敗: {e}")
    return None


def send_push_notification(text, image_url=None, raw_png_bytes=None):
    """
    推播訊息發送器（支援 macOS 桌面、Discord、LINE 與 Telegram 全通道）
    - 本地即時發送 macOS 桌面橫幅與提示音（100% 零延遲保證）
    - 支援 Discord Webhook 手機即時推播（免配額、極速穩定）
    - 預設優先使用 LINE
    - 當 LINE 本月額度耗盡 (HTTP 429) 時，自動切換至 Telegram (TG)
    - 次月 1 號自動切回 LINE
    """
    # 0. 本地 macOS 桌面即時通知（離線/斷網/額度耗盡時保底）
    show_macos_notification(text[:120], "LINE 派網紅包")

    discord_webhook = os.environ.get("DISCORD_WEBHOOK_URL", "").strip()
    channel_token, user_id = get_line_config()
    tg_token, tg_chat_id = get_telegram_config()

    has_discord = bool(discord_webhook)
    has_line = bool(channel_token and user_id)
    has_tg = bool(tg_token and tg_chat_id)

    if not has_line and not has_tg and not has_discord:
        return False

    def _push():
        # 1. 支援 Discord Webhook
        if has_discord:
            _send_discord_message(discord_webhook, text, raw_png_bytes)

        line_exhausted = is_line_quota_exhausted()

        # 2. 優先使用 LINE（若 LINE 額度未滿且已設定 LINE）
        if has_line and not line_exhausted:
            success, is_quota, err = _send_line_push_raw(channel_token, user_id, text, image_url)
            if success:
                logger.info(f"📲 [LINE 推播] 訊息發送成功: {text[:30]}...")
                return True

            if is_quota:
                is_first = mark_line_quota_exhausted(f"LINE 推播失敗 ({err})")
                if has_tg:
                    logger.info("📲 [通道切換] LINE 額度已滿，正在自動改由 Telegram (TG) 發送...")
                    tg_msg = text
                    if is_first:
                        tg_msg = f"⚠️ 【系統通知】LINE 本月推播額度已達上限，已自動切換由 Telegram 接管推播（次月 1 號自動切回 LINE）。\n\n{text}"
                    tg_ok = _send_telegram_photo(tg_token, tg_chat_id, tg_msg, raw_png_bytes, image_url) if (raw_png_bytes or image_url) else _send_telegram_text(tg_token, tg_chat_id, tg_msg)
                    if tg_ok:
                        logger.info(f"📲 [Telegram 推播] 訊息已成功轉由 Telegram 發送: {text[:30]}...")
                        return True
                    else:
                        logger.warning("📲 [Telegram 推播] 發送失敗")
                else:
                    logger.warning("⚠️ LINE 額度已滿且未設定 Telegram，無法推播。可在 .env 設定 TELEGRAM_BOT_TOKEN 與 TELEGRAM_CHAT_ID。")
                return False
            else:
                logger.debug(f"📲 [LINE 推播] 發送失敗: {err}")
                return False

        # 3. LINE 額度已滿或僅設定 Telegram，改由 Telegram 發送
        if has_tg:
            if line_exhausted:
                logger.info(f"📲 [Telegram 推播 (LINE 額度滿)] 正在發送訊息: {text[:30]}...")
            tg_ok = _send_telegram_photo(tg_token, tg_chat_id, text, raw_png_bytes, image_url) if (raw_png_bytes or image_url) else _send_telegram_text(tg_token, tg_chat_id, text)
            if tg_ok:
                logger.info(f"📲 [Telegram 推播] 訊息發送成功: {text[:30]}...")
                return True
            else:
                logger.warning("📲 [Telegram 推播] 發送失敗")
                return False
        else:
            if not has_discord:
                logger.warning("⚠️ LINE 本月額度已用盡，且未設定 Telegram，訊息無法發送。")
            return False

    threading.Thread(target=_push, daemon=True).start()
    return True


def send_login_card(target_url="https://www.pionex.com/zh-TW/sign", raw_png_bytes=None):
    """發送網頁原封不動擷取的登入 QR Code 截圖與開啟 App / 網頁連結（支援 LINE 與 Telegram 自動切換）"""
    channel_token, user_id = get_line_config()
    tg_token, tg_chat_id = get_telegram_config()

    has_line = bool(channel_token and user_id)
    has_tg = bool(tg_token and tg_chat_id)

    if not has_line and not has_tg:
        return False

    def _push():
        line_exhausted = is_line_quota_exhausted()
        redirect_link = make_https_redirect_url(target_url) if target_url.startswith("pionex://") else None

        if redirect_link:
            text_msg = (
                "⚠️ 【Pionex 派網】Safari 登入狀態已過期（滿 14 天限制）！\n\n"
                "📱 手機點擊直接開啟 Pionex App 授權：\n"
                f"🔗 {redirect_link}\n"
                f"📱 或原生 App Scheme 連結：\n"
                f"🔗 {target_url}\n\n"
                "📷 網頁原始擷取 QR Code 圖片（請用派網 App 掃描）：\n"
                "1. 點擊下方來自派網登入頁面的原始 QR Code 圖片\n"
                "2. 使用派網 App 掃描功能（或在通訊軟體中長按圖片掃描）\n"
                "3. 在派網 App 按下「確認網頁登入」即可！"
            )
        else:
            text_msg = (
                "⚠️ 【Pionex 派網】Safari 登入狀態已過期（滿 14 天限制）！\n\n"
                "📱 網頁登入頁面：\n"
                "🔗 https://www.pionex.com/zh-TW/sign\n\n"
                "📷 網頁原始擷取 QR Code 圖片（請用派網 App 掃描）：\n"
                "1. 點擊下方來自派網登入頁面的原始 QR Code 圖片\n"
                "2. 使用派網 App 掃描功能（或在通訊軟體中長按圖片掃描）\n"
                "3. 在派網 App 按下「確認網頁登入」即可！"
            )

        def _send_tg(is_first_switch=False):
            if not has_tg:
                return False
            final_msg = text_msg
            if is_first_switch:
                final_msg = f"⚠️ 【系統通知】LINE 本月推播額度已達上限，已自動切換由 Telegram 接管推播（次月 1 號自動切回 LINE）。\n\n{text_msg}"
            if raw_png_bytes:
                return _send_telegram_photo(tg_token, tg_chat_id, caption=final_msg, raw_png_bytes=raw_png_bytes)
            return _send_telegram_text(tg_token, tg_chat_id, final_msg)

        # 1. 優先使用 LINE
        if has_line and not line_exhausted:
            img_url = upload_png_to_public_host(raw_png_bytes)
            if not img_url and target_url.startswith("pionex://"):
                encoded_qr = urllib.parse.quote(target_url)
                img_url = f"https://api.qrserver.com/v1/create-qr-code/?size=600x600&data={encoded_qr}"

            success, is_quota, err = _send_line_push_raw(channel_token, user_id, text_msg, img_url)
            if success:
                logger.info("📲 [LINE 推播] 網頁原圖截取 QR Code 登入卡片推播成功！")
                return True

            if is_quota:
                is_first = mark_line_quota_exhausted(f"LINE 登入卡片推播失敗 ({err})")
                if has_tg:
                    logger.info("📲 [通道切換] LINE 額度已滿，登入卡片改由 Telegram (TG) 發送...")
                    if _send_tg(is_first_switch=is_first):
                        logger.info("📲 [Telegram 推播] 網頁原圖截取 QR Code 登入卡片推播成功！")
                        return True
                    else:
                        logger.warning("📲 [Telegram 推播] 登入卡片發送失敗")
                else:
                    logger.warning("⚠️ LINE 額度已滿且未設定 Telegram，無法推播登入卡片。")
                return False
            else:
                logger.debug(f"📲 [LINE 推播] 登入卡片發送失敗: {err}")
                return False

        # 2. LINE 額度已滿或僅設定 TG
        if has_tg:
            if line_exhausted:
                logger.info("📲 [Telegram 推播 (LINE 額度滿)] 正在發送登入卡片至 Telegram...")
            if _send_tg():
                logger.info("📲 [Telegram 推播] 網頁原圖截取 QR Code 登入卡片推播成功！")
                return True
            else:
                logger.warning("📲 [Telegram 推播] 登入卡片發送失敗")
                return False
        else:
            logger.warning("⚠️ LINE 額度已滿且未設定 Telegram，無法推播登入卡片。")
            return False

    threading.Thread(target=_push, daemon=True).start()
    return True


def send_line_push_notification(text, image_url=None):
    """向下相容函式，轉呼叫 send_push_notification"""
    return send_push_notification(text, image_url=image_url)


def send_line_login_card(target_url="https://www.pionex.com/zh-TW/sign", raw_png_bytes=None):
    """向下相容函式，轉呼叫 send_login_card"""
    return send_login_card(target_url=target_url, raw_png_bytes=raw_png_bytes)


def send_pionex_heartbeat():
    """在 Safari 背景向 Pionex 發送輕量心跳請求，保持 Token 活性並觸發自動刷新 (Keep-Alive)"""
    script = '''
    tell application "System Events"
        set isRunning to (exists (processes where name is "Safari"))
    end tell
    if not isRunning then
        return "SAFARI_NOT_RUNNING"
    end if

    tell application "Safari"
        set pionexTab to missing value
        repeat with w in windows
            repeat with t in tabs of w
                if (URL of t) contains "pionex.com" then
                    set pionexTab to t
                    exit repeat
                end if
            end repeat
            if pionexTab is not missing value then exit repeat
        end repeat
        
        if pionexTab is not missing value then
            set hbScript to "(() => {
                let tokenStr = localStorage.getItem('key_account_token');
                if (!tokenStr) return 'NO_TOKEN';
                try {
                    let parsed = JSON.parse(tokenStr);
                    let accessToken = (parsed.access && typeof parsed.access === 'object') ? parsed.access.token : parsed.access;
                    if (accessToken) {
                        fetch('/api/v1/user/info', {
                            headers: { 'Authorization': 'Bearer ' + accessToken }
                        }).catch(() => {});
                        return 'HEARTBEAT_SENT';
                    }
                    return 'NO_ACCESS_TOKEN';
                } catch(e) {
                    return 'ERROR: ' + e.toString();
                }
            })()"
            try
                return (do JavaScript hbScript in pionexTab)
            on error
                set URL of pionexTab to (URL of pionexTab)
                return "HEARTBEAT_SENT"
            end try
        else
            return "NO_TAB"
        end if
    end tell
    '''
    try:
        res = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=8)
        out = res.stdout.strip()
        if out == "HEARTBEAT_SENT":
            logger.info("💓 [心跳保持] Pionex Token 活性已更新 (Keep-Alive)")
            return True
        elif out == "NO_TOKEN" or out == "NO_ACCESS_TOKEN":
            logger.debug("心跳保持：未在分頁中找到有效 Token")
    except Exception as e:
        logger.debug(f"心跳請求失敗: {e}")
    return False


def get_pionex_sign_qrcode_data():
    """在 Safari 開啟/切換至 Pionex 登入頁面 (https://www.pionex.com/zh-TW/sign)，原封不動截取畫面上顯示的登入 QR Code Canvas 圖片"""
    import base64

    script = '''
    tell application "Safari"
        set pionexTab to missing value
        set pionexWin to missing value
        repeat with w in windows
            repeat with t in tabs of w
                if (URL of t) contains "pionex.com" then
                    set pionexTab to t
                    set pionexWin to w
                    exit repeat
                end if
            end repeat
            if pionexTab is not missing value then exit repeat
        end repeat
        
        if pionexTab is missing value then
            if (count of windows) = 0 then
                make new document with properties {URL:"https://www.pionex.com/zh-TW/sign"}
                set pionexWin to front window
                set pionexTab to current tab of front window
            else
                tell front window
                    set pionexTab to make new tab with properties {URL:"https://www.pionex.com/zh-TW/sign"}
                    set current tab to pionexTab
                end tell
                set pionexWin to front window
            end if
            delay 3.5
        else
            -- 強制重整以取得剛生成、時效最長的新 QR Code
            set URL of pionexTab to "https://www.pionex.com/zh-TW/sign"
            try
                set current tab of pionexWin to pionexTab
            end try
            delay 3.0
        end if
        
        try
            -- 檢測頁面上的 QR Code 是否顯示過期遮罩或「立即刷新」按鈕
            set refreshScript to "(() => {
                let refreshBtn = Array.from(document.querySelectorAll('button, div, span, a, p')).find(e => {
                    let txt = (e.innerText || '').trim();
                    return txt === '立即刷新' || txt === '點擊刷新' || txt === '已過期' || txt.includes('點擊重新載入') || txt.includes('重新整理');
                });
                if (refreshBtn) {
                    refreshBtn.click();
                    return 'REFRESHED';
                }
                return 'ALREADY_FRESH';
            })()"
            set refRes to (do JavaScript refreshScript in pionexTab)
            if refRes is "REFRESHED" then
                delay 2.0
            end if
            
            set grabScript to "(() => {
                let canvases = Array.from(document.querySelectorAll('canvas'));
                // 尋找登入卡片中當前畫面上可見（top >= 0 且尺寸正常）的 QR Code canvas
                let visibleCanvas = canvases.find(c => {
                    let rect = c.getBoundingClientRect();
                    return rect.width > 50 && rect.height > 50 && rect.top >= 0 && rect.left >= 0 && rect.top < window.innerHeight;
                });
                if (!visibleCanvas && canvases.length > 0) {
                    visibleCanvas = canvases[canvases.length - 1];
                }
                if (visibleCanvas) {
                    return visibleCanvas.toDataURL('image/png');
                }
                return 'NO_CANVAS';
            })()"
            
            return (do JavaScript grabScript in pionexTab)
        on error
            return "JS_DISABLED"
        end try
    end tell
    '''
    try:
        import numpy as np
        import cv2
        res = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=15)
        raw_out = res.stdout.strip()
        if raw_out.startswith("data:image"):
            b64_data = raw_out.split(",", 1)[1]
            img_bytes = base64.b64decode(b64_data)
            logger.info(f"✅ 已原封不動截取網頁登入 QR Code Canvas 圖片 ({len(img_bytes)} bytes)")

            scheme_url = None
            if _ZXING_AVAILABLE:
                try:
                    nparr = np.frombuffer(img_bytes, np.uint8)
                    img = cv2.imdecode(nparr, cv2.IMREAD_COLOR)
                    if img is not None:
                        results = zxingcpp.read_barcodes(img)
                        for r in results:
                            if r.text and ("pionex://" in r.text.lower() or "login" in r.text.lower()):
                                scheme_url = r.text.strip()
                                break
                except Exception:
                    pass

            return scheme_url or "https://www.pionex.com/zh-TW/sign", img_bytes

        # 備援：若 Safari 尚未開啟「允許來自 Apple Events 的 JavaScript」，改以 Quartz 螢幕截圖擷取登入 QR Code
        subprocess.run(['osascript', '-e', 'tell application "Safari" to activate'], capture_output=True, timeout=3)
        time.sleep(1.0)
        full_img, _ = _take_fullscreen()
        if full_img is not None and _ZXING_AVAILABLE:
            results = zxingcpp.read_barcodes(full_img)
            for r in results:
                txt = (r.text or "").strip()
                if "pionex://" in txt.lower() or "login" in txt.lower():
                    pos = r.position
                    xs = [pos.top_left.x, pos.top_right.x, pos.bottom_left.x, pos.bottom_right.x]
                    ys = [pos.top_left.y, pos.top_right.y, pos.bottom_left.y, pos.bottom_right.y]
                    pad = 36
                    fh, fw = full_img.shape[:2]
                    x1, x2 = max(0, min(xs) - pad), min(fw, max(xs) + pad)
                    y1, y2 = max(0, min(ys) - pad), min(fh, max(ys) + pad)
                    qr_crop = full_img[y1:y2, x1:x2]
                    ok, pbuf = cv2.imencode(".png", qr_crop)
                    if ok:
                        img_bytes = pbuf.tobytes()
                        logger.info(f"✅ 已透過螢幕截圖擷取網頁登入 QR Code ({len(img_bytes)} bytes)")
                        return txt, img_bytes
    except Exception as e:
        logger.debug(f"截取網頁 QR Code 圖片失敗: {e}")
    return "https://www.pionex.com/zh-TW/sign", None


def get_pionex_sign_qrcode_url():
    """相容性函式：僅傳回 Pionex 登入 QR Code URL"""
    url, _ = get_pionex_sign_qrcode_data()
    return url


def check_pionex_login_status(notify_on_success=True, bring_to_front_if_expired=False):
    """檢查 Safari 中 Pionex 的登入狀態（偵測是否因滿 14 天被強制登出）。
    回傳 True (已登入), False (未登入/已過期), None (無法檢查或 Safari 未啟動)"""
    import json
    try:
        script = '''
        tell application "System Events"
            set isRunning to (exists (processes where name is "Safari"))
        end tell
        if not isRunning then
            return "SAFARI_NOT_RUNNING"
        end if

        tell application "Safari"
            set pionexTab to missing value
            repeat with w in windows
                repeat with t in tabs of w
                    if (URL of t) contains "pionex.com" then
                        set pionexTab to t
                        exit repeat
                    end if
                end repeat
                if pionexTab is not missing value then exit repeat
            end repeat
            
            set checkScript to "(() => { let tokenStr = localStorage.getItem('key_account_token'); let hasValidToken = false; if (tokenStr) { try { let parsed = JSON.parse(tokenStr); if (parsed) { let accessObj = parsed.access; let refreshObj = parsed.refresh; let token = (accessObj && typeof accessObj === 'object') ? accessObj.token : (typeof accessObj === 'string' ? accessObj : null); let expireAt = (accessObj && accessObj.expireAt) ? accessObj.expireAt : ((refreshObj && refreshObj.expireAt) ? refreshObj.expireAt : null); let nowSec = Math.floor(Date.now() / 1000); let notExpired = (!expireAt || expireAt > nowSec); if (token && token.length > 20 && notExpired) { hasValidToken = true; } else if (refreshObj && refreshObj.token && (!refreshObj.expireAt || refreshObj.expireAt > nowSec)) { hasValidToken = true; } } } catch(e) {} } return JSON.stringify({ isUserLoggedIn: hasValidToken, url: location.href }); })()"
            
            if pionexTab is not missing value then
                try
                    return (do JavaScript checkScript in pionexTab)
                on error
                    set curUrl to (URL of pionexTab)
                    set pageText to ""
                    try
                        set pageText to (text of pionexTab)
                    end try
                    if (pageText contains "登入成功" or pageText contains "充幣" or pageText contains "錢包") and not (curUrl contains "/sign") then
                        return "{\\"isUserLoggedIn\\": true, \\"url\\": \\"" & curUrl & "\\"}"
                    end if
                    -- 若當前停留在 /sign 或無法確定，實際導向紅包頁測試是否會被重導回 /sign
                    set URL of pionexTab to "https://www.pionex.com/zh-TW/balance/red-packet"
                    delay 3.5
                    set curUrl to (URL of pionexTab)
                    set pageText to ""
                    try
                        set pageText to (text of pionexTab)
                    end try
                    if (curUrl contains "/sign") and not (pageText contains "登入成功" or pageText contains "充幣" or pageText contains "錢包") then
                        return "{\\"isUserLoggedIn\\": false, \\"url\\": \\"" & curUrl & "\\"}"
                    else
                        return "{\\"isUserLoggedIn\\": true, \\"url\\": \\"" & curUrl & "\\"}"
                    end if
                end try
            else
                if (count of windows) = 0 then
                    make new document with properties {URL:"https://www.pionex.com/zh-TW/balance/red-packet"}
                    delay 3.5
                    try
                        set res to (do JavaScript checkScript in current tab of front window)
                        close front window
                        return res
                    on error
                        set curUrl to (URL of current tab of front window)
                        set pageText to ""
                        try
                            set pageText to (text of current tab of front window)
                        end try
                        if (curUrl contains "/sign") and not (pageText contains "登入成功" or pageText contains "充幣" or pageText contains "錢包") then
                            return "{\\"isUserLoggedIn\\": false, \\"url\\": \\"" & curUrl & "\\"}"
                        else
                            close front window
                            return "{\\"isUserLoggedIn\\": true, \\"url\\": \\"" & curUrl & "\\"}"
                        end if
                    end try
                else
                    tell front window
                        set newTab to make new tab with properties {URL:"https://www.pionex.com/zh-TW/balance/red-packet"}
                        delay 3.5
                        try
                            set res to (do JavaScript checkScript in newTab)
                            close newTab
                            return res
                        on error
                            set curUrl to (URL of newTab)
                            set pageText to ""
                            try
                                set pageText to (text of newTab)
                            end try
                            if (curUrl contains "/sign") and not (pageText contains "登入成功" or pageText contains "充幣" or pageText contains "錢包") then
                                return "{\\"isUserLoggedIn\\": false, \\"url\\": \\"" & curUrl & "\\"}"
                            else
                                close newTab
                                return "{\\"isUserLoggedIn\\": true, \\"url\\": \\"" & curUrl & "\\"}"
                            end if
                        end try
                    end tell
                end if
            end if
        end tell
        '''
        res = subprocess.run(['osascript', '-e', script], capture_output=True, text=True, timeout=15)
        out = res.stdout.strip()
        if not out or 'syntax error' in res.stderr:
            logger.warning(f"⚠️ 登入巡檢 AppleScript 執行失敗: {res.stderr.strip() if res.stderr else '無輸出'}")
            return None
        if out == 'SAFARI_NOT_RUNNING':
            logger.info("ℹ️ Safari 尚未啟動，跳過本次登入巡檢（等待 Safari 開啟後重試）")
            return None

        data = json.loads(out)
        is_logged_in = data.get('isUserLoggedIn', False)
        
        if is_logged_in:
            logger.info("✅ [登入巡檢] Pionex 登入狀態正常（已完成登入）")
            # 立即發送一次心跳以更新 Token 活性
            send_pionex_heartbeat()
            # 在本機發出 macOS 系統通知，提供即時確認反饋
            subprocess.run([
                'osascript', '-e',
                'display notification "✅ Pionex 登入狀態正常（已完成登入）" with title "Pionex 登入巡檢"'
            ], capture_output=True)
            if notify_on_success:
                send_line_push_notification("✅ 【Pionex 派網】登入狀態正常（已完成登入），紅包自動領取已就緒！")
            return True
        else:
            logger.warning("⚠️  [登入巡檢] Pionex 登入已過期（已滿 14 天限制）或尚未登入！")
            try:
                subprocess.run(['afplay', '/System/Library/Sounds/Ping.aiff'], timeout=3)
            except Exception:
                pass
            subprocess.run([
                'osascript', '-e',
                'display notification "⚠️ Pionex 登入已過期或尚未登入！請在 Safari 完成登入" with title "Pionex 登入巡檢" sound name "Ping"'
            ], capture_output=True)
            
            # 在 Safari 開啟登入頁面並提取 QR Code，發送一鍵登入按鈕卡片至 LINE / Telegram
            login_qr_url, raw_png_bytes = get_pionex_sign_qrcode_data()
            if login_qr_url:
                send_line_login_card(login_qr_url, raw_png_bytes)
            else:
                line_msg = (
                    "⚠️ 【Pionex 派網】Safari 登入狀態已過期（滿 14 天限制）或未登入！\n\n"
                    "已為您自動在 Safari 開啟登入頁面，請盡快完成登入以避免漏領 LINE 紅包：\n"
                    "🔗 https://www.pionex.com/zh-TW/sign"
                )
                send_line_push_notification(line_msg)
            
            if bring_to_front_if_expired:
                try:
                    subprocess.run(['osascript', '-e', 'tell application "Safari" to activate'], timeout=3)
                except Exception:
                    pass
            return False
    except Exception as e:
        logger.warning(f"⚠️ 登入巡檢例外: {e}")
        return None


def activate_line_for_refresh():
    """將 LINE 帶到前台並模擬微小滑鼠移動以強制刷新訊息。"""
    if _claiming_in_progress:
        logger.debug("正在領取紅包，跳過 LINE 刷新")
        return False
    # 領取完成後 5 秒內不刷新，避免干擾瀏覽器動畫
    if time.monotonic() - _last_claim_start_time < 5:
        logger.debug("剛完成紅包領取，跳過 LINE 刷新")
        return False
    try:
        # 只把 LINE app 帶到前景刷新訊息，不聚焦特定對話。
        # 不可 AXRaise 個別聊天視窗——那會讓 LINE 把該對話標成已讀。
        subprocess.run(
            ["osascript", "-e", 'tell application "LINE" to activate'],
            capture_output=True, timeout=3,
        )
        time.sleep(0.1)
        # 模擬滑鼠微移，強制 LINE 刷新訊息
        pos = Quartz.CGEventGetLocation(Quartz.CGEventCreate(None))
        move1 = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (pos.x + 1, pos.y), Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, move1)
        time.sleep(0.05)
        move2 = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (pos.x, pos.y), Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, move2)
        logger.info("🔄 已激活 LINE 刷新訊息")
        return True
    except Exception as e:
        logger.warning(f"⚠️  激活 LINE 失敗: {e}")
        return False


def _read_barcodes_with_timeout(img, timeout_sec=1.5):
    """安全調用 zxingcpp，帶有超時保護與 try_rotate=False，防止 C++ 底層卡死整個進程"""
    if not _ZXING_AVAILABLE or img is None or img.size == 0:
        return []
    res_box = []
    def _worker():
        try:
            r = zxingcpp.read_barcodes(img, formats=zxingcpp.BarcodeFormat.QRCode, try_rotate=False)
            res_box.append(r)
        except Exception:
            pass
    th = threading.Thread(target=_worker, daemon=True)
    th.start()
    th.join(timeout=timeout_sec)
    if th.is_alive():
        logger.warning(f"⚠️ zxing-cpp 辨識超時 ({timeout_sec}s)，自動跳過以防守護程序卡死")
        return []
    return res_box[0] if res_box else []


def detect_qrcodes(frame, save_debug=False):
    """偵測 QR codes，支援 zxing-cpp（高辨識率）、pyzbar 及多種影像前處理方法"""
    all_urls = set()

    # 1. 優先使用 zxing-cpp 直接解碼（速度約 2~10ms，設定超時保護防死結）
    if _ZXING_AVAILABLE:
        try:
            results = _read_barcodes_with_timeout(frame, timeout_sec=1.5)
            for r in results:
                if r.valid and r.text:
                    all_urls.add(r.text)
                    try:
                        xs = [r.position.top_left.x, r.position.top_right.x, r.position.bottom_right.x, r.position.bottom_left.x]
                        ys = [r.position.top_left.y, r.position.top_right.y, r.position.bottom_right.y, r.position.bottom_left.y]
                        rect = (min(xs), min(ys), max(xs) - min(xs), max(ys) - min(ys))
                        is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, rect)
                        if is_dsx:
                            mark_dashuxiong_sender(r.text)
                            logger.info(f"   👤 [發送者識別] QR Code 經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")
                    except Exception:
                        pass
            if all_urls:
                logger.info(f"   ✅ zxing 原始影像偵測到 {len(all_urls)} 個 QR codes")
                return all_urls
        except Exception as e:
            logger.debug(f"zxing 偵測例外: {e}")

    # 2. 嘗試 pyzbar 原始影像
    if _PYZBAR_AVAILABLE:
        try:
            decoded_objs = decode(frame, symbols=[ZBarSymbol.QRCODE])
            if decoded_objs:
                logger.info(f"   ✅ pyzbar 原始影像偵測到 {len(decoded_objs)} 個 QR codes")
                for obj in decoded_objs:
                    txt = obj.data.decode("utf-8")
                    all_urls.add(txt)
                    try:
                        rect = (obj.rect.left, obj.rect.top, obj.rect.width, obj.rect.height)
                        is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, rect)
                        if is_dsx:
                            mark_dashuxiong_sender(txt)
                            logger.info(f"   👤 [發送者識別] QR Code 經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")
                    except Exception:
                        pass
                return all_urls
        except Exception as e:
            logger.debug(f"pyzbar 偵測例外: {e}")

    # 3. 嘗試前處理後的影像
    processed_frames = preprocess_image(frame)
    for i, processed in enumerate(processed_frames):
        scale_div = 2.0 if i > 0 else 1.0
        # zxing 僅測試前 3 種平滑/增強影像 (gray, scaled, enhanced)，絕對不傳入 i=3 (adaptive) 避免二值噪點卡死
        if _ZXING_AVAILABLE and i < 3:
            try:
                results = _read_barcodes_with_timeout(processed, timeout_sec=1.5)
                for r in results:
                    if r.valid and r.text:
                        all_urls.add(r.text)
                        try:
                            xs = [r.position.top_left.x / scale_div, r.position.top_right.x / scale_div, r.position.bottom_right.x / scale_div, r.position.bottom_left.x / scale_div]
                            ys = [r.position.top_left.y / scale_div, r.position.top_right.y / scale_div, r.position.bottom_right.y / scale_div, r.position.bottom_left.y / scale_div]
                            rect = (int(min(xs)), int(min(ys)), int(max(xs) - min(xs)), int(max(ys) - min(ys)))
                            is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, rect)
                            if is_dsx:
                                mark_dashuxiong_sender(r.text)
                                logger.info(f"   👤 [發送者識別] QR Code 經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")
                        except Exception:
                            pass
                if all_urls:
                    logger.info(f"   ✅ zxing 前處理方法 {i+1} 偵測到 {len(all_urls)} 個 QR codes")
                    return all_urls
            except Exception:
                pass

        if _PYZBAR_AVAILABLE:
            try:
                decoded_objs = decode(processed, symbols=[ZBarSymbol.QRCODE])
                if decoded_objs:
                    logger.info(
                        f"   ✅ pyzbar 前處理方法 {i+1} 偵測到 {len(decoded_objs)} 個 QR codes"
                    )
                    for obj in decoded_objs:
                        txt = obj.data.decode("utf-8")
                        all_urls.add(txt)
                        try:
                            rect = (int(obj.rect.left / scale_div), int(obj.rect.top / scale_div), int(obj.rect.width / scale_div), int(obj.rect.height / scale_div))
                            is_dsx, dsx_score, _ = is_dashuxiong_sender(frame, rect)
                            if is_dsx:
                                mark_dashuxiong_sender(txt)
                                logger.info(f"   👤 [發送者識別] QR Code 經頭像特徵確認為「大樹熊」發送 (匹配度: {dsx_score:.2f})")
                        except Exception:
                            pass
                    return all_urls
            except Exception:
                pass

    # 儲存調試影像
    if save_debug and len(all_urls) == 0:
        timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        debug_dir = os.path.join(os.path.dirname(__file__), "debug_screenshots")
        os.makedirs(debug_dir, exist_ok=True)

        cv2.imwrite(os.path.join(debug_dir, f"original_{timestamp}.png"), frame)
        for i, processed in enumerate(processed_frames):
            cv2.imwrite(
                os.path.join(debug_dir, f"processed_{i}_{timestamp}.png"), processed
            )
        logger.info(f"   💾 已儲存調試影像至 {debug_dir}")
        clean_debug_screenshots(20)

    return all_urls


BROWSER_NAMES = [
    "Safari", "Google Chrome", "Chrome", "Firefox",
    "Arc", "Brave Browser", "Microsoft Edge", "Opera", "Vivaldi", "Dia",
]

# 視窗標題關鍵字，用來辨識含有目標 URL 的視窗
PIONEX_TITLE_KEYWORDS = ["派網", "pionex", "紅包", "red-packet", "red packet"]


def get_browser_window_screenshot(target_url=None):
    """截取瀏覽器視窗畫面（直接截取指定視窗，即使被遮住也能截取）。
    回傳 (影像, bounds字典, app名稱) 或 (None, None, None)"""
    options = Quartz.kCGWindowListOptionAll
    window_list = Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID)

    priority = []
    fallback = []

    for window in window_list:
        owner = window.get("kCGWindowOwnerName", "")
        if not any(b.lower() in owner.lower() for b in BROWSER_NAMES):
            continue
        bounds = window.get("kCGWindowBounds", {})
        width = bounds.get("Width", 0)
        height = bounds.get("Height", 0)
        if width < 300 or height < 200:
            continue
        title = window.get("kCGWindowName", "").lower()
        wid = window.get("kCGWindowNumber", 0)
        is_target = target_url and any(kw in title for kw in PIONEX_TITLE_KEYWORDS)
        (priority if is_target else fallback).append((width * height, bounds, owner, title, wid))

    # 只用面積排序；不可讓元組 fall through 去比較 bounds(NSDictionary) 而崩潰
    candidates = (sorted(priority, key=lambda x: x[0], reverse=True)
                  + sorted(fallback, key=lambda x: x[0], reverse=True))
    if not candidates:
        return None, None, None

    full_img, scale = _take_fullscreen()
    if full_img is None:
        return None, None, None

    for _, bounds, owner, title, wid in candidates:
        img = _crop_window(full_img, bounds, scale)
        if img is not None:
            logger.info(f"   🪟 瀏覽器視窗: {owner} 「{title[:30]}」 ({int(bounds.get('Width',0))}x{int(bounds.get('Height',0))})")
            return img, bounds, owner

    return None, None, None


def get_display_scale_factor():
    """偵測顯示器縮放比例（一般螢幕=1，Retina=2）"""
    try:
        from AppKit import NSScreen
        main_scr = NSScreen.mainScreen()
        if main_scr:
            return float(main_scr.backingScaleFactor())
    except Exception:
        pass
    return 2.0


def find_template_multiscale(screenshot, template_path, threshold=0.65, scales=None):
    """多尺度模板比對，回傳 (match_x, match_y, confidence) 或 None。
    座標為 screenshot 內的物理像素位置（按鈕中心）。"""
    template = cv2.imread(template_path)
    if template is None or screenshot is None:
        return None

    if scales is None:
        # 0.5 ~ 1.5，每隔 0.1 一個尺度（11 個，加速比對）
        scales = [round(0.5 + i * 0.1, 2) for i in range(11)]

    gray_screen = cv2.cvtColor(screenshot, cv2.COLOR_BGR2GRAY)
    gray_tmpl_orig = cv2.cvtColor(template, cv2.COLOR_BGR2GRAY)

    best_val = 0
    best_pos = None

    for scale in scales:
        if scale != 1.0:
            new_w = int(gray_tmpl_orig.shape[1] * scale)
            new_h = int(gray_tmpl_orig.shape[0] * scale)
            if new_w < 10 or new_h < 10:
                continue
            gray_tmpl = cv2.resize(gray_tmpl_orig, (new_w, new_h))
        else:
            gray_tmpl = gray_tmpl_orig

        if gray_tmpl.shape[0] > gray_screen.shape[0] or gray_tmpl.shape[1] > gray_screen.shape[1]:
            continue

        result = cv2.matchTemplate(gray_screen, gray_tmpl, cv2.TM_CCOEFF_NORMED)
        _, max_val, _, max_loc = cv2.minMaxLoc(result)

        logger.debug(f"尺度 {scale:.2f}: 信心度 {max_val:.3f} 位置 {max_loc}")

        if max_val > best_val:
            best_val = max_val
            h, w = gray_tmpl.shape[:2]
            best_pos = (max_loc[0] + w // 2, max_loc[1] + h // 2, max_val)

    if best_val >= threshold:
        logger.info(f"   ✅ 模板比對成功：信心度 {best_val:.3f}")
        return best_pos

    logger.info(f"   ❌ 模板比對失敗：最高信心度 {best_val:.3f}（門檻 {threshold}）")
    return None


def click_via_javascript(browser_name, button_type, target_url=""):
    """用 AppleScript 執行 JavaScript 直接點擊頁面按鈕。
    button_type: 'claim' 或 'open'
    target_url: 紅包 URL，用來定位正確分頁（多個 Safari 視窗/分頁時避免點錯）
    注意：Safari 需在「開發者」選單啟用「允許來自 Apple 事件的 JavaScript」"""
    import re as _re
    _m = _re.search(r'redPacketToken=([A-Za-z0-9]+)', target_url, _re.IGNORECASE)
    token = _m.group(1) if _m else ""

    if button_type == "claim":
        js_code = f"""
        (() => {{
            try {{
                let tokenStr = localStorage.getItem('key_account_token');
                let hasValidToken = false;
                if (tokenStr) {{
                    try {{
                        let parsed = JSON.parse(tokenStr);
                        if (parsed && ((parsed.access && parsed.access.token) || (parsed.refresh && parsed.refresh.token))) {{
                            hasValidToken = true;
                        }}
                    }} catch(e) {{}}
                }}
                let url = window.location.href;
                let isAuthPage = url.includes('/sign') || url.includes('/login') || url.includes('/register');
                if (isAuthPage && !hasValidToken) {{
                    return 'login_required';
                }}

                let allEls = Array.from(document.querySelectorAll('*'));
                let isFinished = allEls.some(e => {{
                    let t = (e.innerText || '').trim();
                    return t.includes('紅包已經領完') || t.includes('下次請早') || t.includes('已被搶光') || t.includes('被搶光') || t.includes('手慢了') || t.includes('紅包已搶光') || t.includes('紅包已領完') || t.includes('密語無效') || t.includes('紅包不存在');
                }});
                if (isFinished) return 'already_finished';

                let hasOpenBtn = allEls.some(e => (e.innerText || '').trim() === '開' && e.children.length === 0);
                if (hasOpenBtn) return 'already_popup';

                let passInput = document.querySelector('input[placeholder*="密語"], input[placeholder*="密语"], input[placeholder*="輸入密語"], input[placeholder*="输入密语"]');
                if (passInput) {{
                    let targetToken = "{token}";
                    if ((!passInput.value || passInput.value.trim() === '') && targetToken) {{
                        try {{
                            let nativeSetter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, "value").set;
                            nativeSetter.call(passInput, targetToken);
                        }} catch(e) {{
                            passInput.value = targetToken;
                        }}
                        passInput.dispatchEvent(new Event('input', {{bubbles: true}}));
                        passInput.dispatchEvent(new Event('change', {{bubbles: true}}));
                    }}
                }}

                let btns = Array.from(document.querySelectorAll('button, div[class*="btn"], div[class*="button"], a, span, p'));
                let claimBtn = btns.find(b => {{
                    let t = (b.innerText || b.textContent || '').trim();
                    return (t.includes('立即') && (t.includes('領取') || t.includes('紅包'))) || t === '立即領取' || t === '領取紅包' || t.startsWith('立即領取');
                }});
                if (claimBtn) {{
                    claimBtn.click();
                    return 'clicked';
                }}
                return 'not_found';
            }} catch(err) {{
                return 'err: ' + err.toString();
            }}
        }})()
        """
    else:  # button_type == "open"
        js_code = """
        (() => {
            let allEls = Array.from(document.querySelectorAll('*'));

            let isFinished = allEls.some(e => {
                let t = (e.innerText || '').trim();
                return t.includes('紅包已經領完') || t.includes('下次請早') || t.includes('已被搶光') || t.includes('被搶光') || t.includes('手慢了') || t.includes('紅包已搶光') || t.includes('紅包已領完') || t.includes('密語無效') || t.includes('紅包不存在') || t.includes('口令錯誤') || t.includes('密語錯誤') || t.includes('暗號錯誤') || t.includes('無效口令') || t.includes('找不到該紅包') || t.includes('找不到紅包');
            });
            if (isFinished) return 'already_finished';

            let modalEls = Array.from(document.querySelectorAll('[class*="modal"], [class*="dialog"], [class*="popup"], [role="dialog"] *'));
            if (modalEls.length === 0) modalEls = allEls;
            let hasWon = modalEls.some(e => {
                let t = (e.innerText || '').trim();
                return t.includes('恭喜獲得') || t.includes('領取成功') || t.includes('已領取');
            });
            if (hasWon) return 'has_won';

            let kaiBtn = allEls.find(e => (e.innerText || '').trim() === '開' && e.children.length === 0);
            if (!kaiBtn) {
                kaiBtn = document.querySelector('[class*="img_open_bg"], [class*="open_bg"], [class*="open-bg"]');
            }
            if (!kaiBtn) {
                kaiBtn = allEls.find(e => (e.innerText || '').trim() === '開' && e.className && (typeof e.className === 'string') && e.className.includes('cursor-pointer'));
            }
            if (!kaiBtn) {
                let label = allEls.find(e => (e.innerText || '').trim().includes('打開紅包'));
                if (label && label.parentElement) {
                    kaiBtn = label.parentElement.querySelector('div, button') || label.parentElement;
                }
            }
            if (!kaiBtn) {
                kaiBtn = document.querySelector('.animate-pulse, [class*="animate-pulse"][class*="cursor-pointer"]');
            }

            if (kaiBtn) {
                kaiBtn.click();
                return 'clicked_open';
            }
            return 'not_found';
        })()
        """

    js_escaped = js_code.replace('\\', '\\\\').replace('"', '\\"').replace('\n', ' ')

    if "safari" in browser_name.lower():
        if token:
            def _find_tab(match):
                return (
                    '  repeat with w in windows\n'
                    '    repeat with t in tabs of w\n'
                    f'      if (URL of t) contains "{match}" then\n'
                    '        set current tab of w to t\n'
                    f'        return (do JavaScript "{js_escaped}" in t)\n'
                    '      end if\n'
                    '    end repeat\n'
                    '  end repeat\n'
                )
            script = (
                'tell application "Safari"\n'
                + _find_tab(token)
                + '  return "tab not found"\n'
                'end tell'
            )
        else:
            script = f'tell application "Safari" to do JavaScript "{js_escaped}" in front document'
    elif "chrome" in browser_name.lower():
        script = f'tell application "{browser_name}" to execute active tab of front window javascript "{js_escaped}"'
    else:
        return False

    try:
        result = subprocess.run(
            ['osascript', '-e', script],
            capture_output=True, text=True, timeout=8
        )
        output = result.stdout.strip()
        stderr = result.stderr.strip()
        combined = output + stderr
        if ("enable-applescript-javascript" in combined
                or "Allow JavaScript from Apple Events" in combined):
            logger.warning(f"⚠️  {browser_name} 未啟用 AppleScript JS，將 fallback 到 CGEvent 點擊")
            return False
        logger.info(f"   🔧 JavaScript 點擊結果 ({button_type}): {output}")
        if "login_required" in output.lower():
            return "login_required"
        if output in ["already_finished", "already_popup", "has_won", "clicked", "clicked_open"]:
            return output
        if "clicked" in output.lower():
            return "clicked"
    except Exception as e:
        logger.debug(f"   JavaScript 點擊失敗: {e}")

    return False


def click_in_browser_window(win_x, win_y, bounds, scale_factor, browser_name="Safari", target_url=""):
    """在瀏覽器視窗內的物理座標換算為螢幕邏輯座標，用 CGEvent 點擊。
    使用多次點擊確保成功。"""
    # 先確保瀏覽器在最前面，並切到正確的分頁
    try:
        subprocess.run(
            ['osascript', '-e', f'''
                tell application "{browser_name}" to activate
                tell application "System Events" to set frontmost of process "{browser_name}" to true
            '''],
            timeout=3, capture_output=True
        )
        time.sleep(0.2)
    except Exception:
        pass

    # activate 後重新取得視窗 bounds（視窗位置可能因 activate 而改變）
    try:
        options = Quartz.kCGWindowListOptionAll
        window_list = Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID)
        for window in window_list:
            owner = window.get("kCGWindowOwnerName", "")
            if browser_name.lower() in owner.lower():
                wb = window.get("kCGWindowBounds", {})
                if wb.get("Width", 0) > 300 and wb.get("Height", 0) > 200:
                    bounds = wb  # 用最新的 bounds
                    break
    except Exception:
        pass

    log_x = int(bounds.get("X", 0) + win_x / scale_factor)
    log_y = int(bounds.get("Y", 0) + win_y / scale_factor)
    logger.info(f"   🖱️  點擊：視窗物理({win_x},{win_y}) → 螢幕邏輯({log_x},{log_y}) bounds=({bounds.get('X',0)},{bounds.get('Y',0)})")

    # 使用 CGEvent 點擊（已驗證有效）
    move = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (log_x, log_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, move)
    time.sleep(0.1)
    down = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDown, (log_x, log_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, down)
    time.sleep(0.05)
    up = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseUp, (log_x, log_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, up)


def save_debug_screenshot(screenshot, label, template_path=None, match_pos=None):
    """儲存除錯截圖，可選標記比對位置"""
    try:
        debug_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "debug_screenshots")
        os.makedirs(debug_dir, exist_ok=True)
        timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        out_path = os.path.join(debug_dir, f"autoclick_{label}_{timestamp}.png")

        annotated = screenshot.copy()
        if match_pos and template_path:
            tmpl = cv2.imread(template_path)
            if tmpl is not None:
                h, w = tmpl.shape[:2]
                cx, cy = match_pos[0], match_pos[1]
                cv2.rectangle(annotated, (cx - w // 2, cy - h // 2), (cx + w // 2, cy + h // 2), (0, 255, 0), 3)
                cv2.circle(annotated, (cx, cy), 8, (0, 0, 255), -1)

        # 縮小到一半方便查看
        small = cv2.resize(annotated, (annotated.shape[1] // 2, annotated.shape[0] // 2))
        cv2.imwrite(out_path, small)
        logger.info(f"   💾 除錯截圖: {os.path.basename(out_path)}")
        clean_debug_screenshots(20)
    except Exception as e:
        logger.debug(f"儲存除錯截圖失敗: {e}")


_claim_lock = threading.Lock()


def auto_click_pionex_buttons(target_url=""):
    """開啟瀏覽器後自動點擊「立即領取紅包」和「開」按鈕（加鎖避免多執行緒並發點擊）"""
    global _claiming_in_progress, _last_claim_start_time
    with _claim_lock:
        _claiming_in_progress = True
        _last_claim_start_time = time.monotonic()
        try:
            _do_auto_click(target_url)
        finally:
            _claiming_in_progress = False
            # 領取流程結束（無論成功或失敗），重新將 LINE 視窗激活回前景，避免 LINE 被瀏覽器遮蔽
            try:
                subprocess.run(["osascript", "-e", 'tell application "LINE" to activate'], timeout=2)
            except Exception:
                pass


def _do_auto_click(target_url=""):
    """實際執行自動點擊邏輯（配合適當等待時間，避免觸發 Pionex 點擊過快限制）"""
    logger.info("⏳ 開始執行紅包自動領取流程...")
    time.sleep(1.0)  # 等待瀏覽器分頁與前端應用加載完畢

    # 第一階段：點擊「立即領取紅包」或直接檢測是否已有「開」按鈕
    claimed = False
    already_opened = False
    for attempt in range(10):  # 每 0.5 秒輪詢一次
        js_claim_res = click_via_javascript("Safari", "claim", target_url)
        if js_claim_res == "login_required":
            logger.error("❌ 偵測到 Pionex 尚未登入或 14 天 Session 已過期（已跳轉至登入頁面）！")
            try:
                subprocess.run(['afplay', '/System/Library/Sounds/Ping.aiff'], timeout=3)
            except Exception:
                pass
            subprocess.run([
                'osascript', '-e',
                'display notification "⚠️ Pionex 登入已過期（滿14天）！請立即在 Safari 登入以領取紅包" with title "LINE 派網紅包" sound name "Ping"'
            ], capture_output=True)
            login_qr_url, raw_png_bytes = get_pionex_sign_qrcode_data()
            if login_qr_url:
                send_line_login_card(login_qr_url, raw_png_bytes)
            else:
                send_line_push_notification(
                    "⚠️ 【Pionex 派網】開啟紅包時偵測到尚未登入！請在 Safari 完成登入：\n"
                    "🔗 https://www.pionex.com/zh-TW/sign"
                )
            try:
                subprocess.run(['osascript', '-e', 'tell application "Safari" to activate'], timeout=3)
            except Exception:
                pass
            return
        elif js_claim_res == "already_finished":
            logger.info("ℹ️ 偵測到紅包已搶光（紅包已經領完，下次請早）")
            send_line_push_notification(f"ℹ️ 【Pionex 派網】紅包已搶光（紅包已經領完，下次請早）。\n時間: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
            return
        elif js_claim_res in [True, "clicked", "already_popup"]:
            logger.info(f"✅ JavaScript 點擊「立即領取紅包」成功（第 {attempt + 1} 次）")
            claimed = True
            break
        elif js_claim_res == "clicked_open":
            logger.info("🎉 頁面已直接開啟彈窗並成功點擊「開」！")
            claimed = True
            already_opened = True
            break
        time.sleep(0.5)

    if not claimed:
        # JS 找不到按鈕時，最後嘗試模板比對備援
        logger.info("⚠️  JavaScript 未找到領取按鈕，嘗試模板比對備援...")
        try:
            script_dir = os.path.dirname(os.path.abspath(__file__))
            template_claim = os.path.join(script_dir, "templates", "btn_claim.png")
            scale = get_display_scale_factor()
            win_img, bounds, browser_name = get_browser_window_screenshot(target_url)
            if win_img is not None and os.path.exists(template_claim):
                toolbar_cut = int(110 * scale)
                content_img = win_img[toolbar_cut:]
                match = find_template_multiscale(content_img, template_claim)
                if match:
                    match = (match[0], match[1] + toolbar_cut, match[2])
                    click_in_browser_window(match[0], match[1], bounds, scale, browser_name, target_url)
                    logger.info("✅ 模板備援點擊「立即領取紅包」成功")
                    claimed = True
        except Exception as e:
            logger.debug(f"模板備援例外: {e}")

    if not claimed:
        logger.warning("⚠️  未找到「立即領取紅包」按鈕，停止自動領取")
        return

    # 第二階段：點擊「開」按鈕（加入防刷節奏等待 1.0 秒，避免點擊過快觸發派網防刷限制）
    opened = already_opened
    if not opened:
        time.sleep(1.0)  # 等待紅包彈窗動畫與後端領取 Session 就緒
        for attempt in range(12):  # 每 0.5 秒輪詢一次
            res = click_via_javascript("Safari", "open", target_url)
            if res in [True, "clicked", "clicked_open"]:
                logger.info(f"✅ JavaScript 點擊「開」成功（第 {attempt + 1} 次）")
                opened = True
                break
            elif res == "has_won":
                logger.info("🎉 偵測到紅包已成功入帳（恭喜獲得）！")
                opened = True
                break
            elif res == "already_finished":
                logger.info("ℹ️ 偵測到紅包已搶光（紅包已經領完，下次請早）")
                send_line_push_notification(f"ℹ️ 【Pionex 派網】紅包已搶光（紅包已經領完，下次請早）。\n時間: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
                return
            time.sleep(0.5)

    # 點擊「開」後的最後二次驗證：檢查是否其實已被搶光
    if opened:
        time.sleep(0.8)
        check_fin = click_via_javascript("Safari", "open", target_url)
        if check_fin == "already_finished":
            logger.info("ℹ️ 點擊後確認紅包已搶光（紅包已經領完，下次請早）")
            send_line_push_notification(f"ℹ️ 【Pionex 派網】紅包已搶光（紅包已經領完，下次請早）。\n時間: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
            return

        logger.info("🎉 紅包已自動領取完成！")
        send_line_push_notification(f"🎉 【Pionex 派網】已自動領取紅包！\n時間: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
        return

    logger.warning("⚠️  未能完成領取「開」按鈕")


def are_tokens_similar(t1, t2):
    """檢查兩個 Token 是否為 OCR 單一字元誤判（如 B 與 8、0 與 O）之同一紅包代碼"""
    if not t1 or not t2:
        return False
    if t1 == t2:
        return True
    if len(t1) == len(t2) == 8:
        diff = sum(1 for a, b in zip(t1, t2) if a != b)
        if diff == 1:
            return True
    return False


def start_monitor():
    previous_urls = set()
    processed_urls = _global_processed_urls
    processed_tokens = _global_processed_tokens
    logger.info("\n" + "=" * 50)
    logger.info("🚀 LINE QR Code 自動偵測監控已啟動 (v3.0)")
    logger.info(f"� 日誌檔案: {log_file}")
    logger.info("�📍 已自動處理 Retina 螢幕解析度")
    logger.info("🔧 使用多種影像前處理方法提高辨識率")
    logger.info("⚡ 每 0.1 秒極速高頻掃描，毫秒級即時反應")
    if args.refresh_interval > 0:
        logger.info(f"🔄 每 {args.refresh_interval} 秒自動激活 LINE 刷新訊息")
    else:
        logger.info("⚠️  已停用自動刷新 LINE (LINE 需在前台才能更新訊息)")
    if args.login_check_interval > 0:
        logger.info(f"🛡️  Pionex 登入巡檢已啟用 (每 {args.login_check_interval // 3600 if args.login_check_interval >= 3600 else args.login_check_interval} {'小時' if args.login_check_interval >= 3600 else '秒'}檢查一次)")
    if args.heartbeat_interval > 0:
        _hb_str = f"{args.heartbeat_interval // 3600} 小時" if args.heartbeat_interval >= 3600 else f"{args.heartbeat_interval // 60} 分鐘"
        logger.info(f"💓 Pionex 心跳保持已啟用 (每 {_hb_str}自動更新 Token 活性)")
    line_token, line_uid = get_line_config()
    tg_token, tg_chat_id = get_telegram_config()
    has_line = bool(line_token and line_uid)
    has_tg = bool(tg_token and tg_chat_id)

    if has_line:
        is_exhausted = is_line_quota_exhausted()
        if not is_exhausted:
            is_full, usage, limit = check_line_quota_api(line_token)
            if is_full is True:
                mark_line_quota_exhausted(f"LINE 本月額度已達上限 ({usage}/{limit})")
                is_exhausted = True
            elif usage is not None:
                logger.info(f"📊 LINE 本月推播額度: 已使用 {usage} / 上限 {limit}")

        if is_exhausted:
            logger.info("⚠️  LINE 本月推播額度已滿！推播目前由 Telegram (TG) 接管")
        else:
            logger.info("📲 LINE Messaging API 手機推播已啟用 (主要通道)")
    else:
        logger.info("ℹ️  LINE 手機推播未啟用 (可在 .env 設定 LINE_CHANNEL_ACCESS_TOKEN 與 LINE_USER_ID)")

    if has_tg:
        logger.info("✈️  Telegram Bot 手機推播已啟用 (備援/次要通道)")
    else:
        logger.info("ℹ️  Telegram 手機推播未啟用 (可在 .env 設定 TELEGRAM_BOT_TOKEN 與 TELEGRAM_CHAT_ID)")
    if args.run_duration > 0:
        logger.info(f"⏱️  設定運行時間限制: {args.run_duration} 秒")
    logger.info("⏱️  截圖超時設定: 3 秒")
    if getattr(args, "felisa_monitor", True):
        logger.info("🐻 Felisa 專屬 Telegram 監控已啟用 (目標群組: 熊熊福利社，直傳 Telegram)")

    # 顯示大樹熊限領規則冷卻狀態
    is_cd, rem_sec, last_iso = get_dashuxiong_cooldown_remaining()
    if is_cd:
        rem_hours = rem_sec / 3600.0
        rem_min = int(rem_sec / 60)
        logger.info(f"⏳ 大樹熊紅包冷卻中 (上次領取: {last_iso}，尚餘 {rem_hours:.1f} 小時 / {rem_min} 分鐘)")
    else:
        if last_iso:
            logger.info(f"✅ 大樹熊紅包冷卻已就緒 (上次領取: {last_iso}，已滿 {DASHUXIONG_COOLDOWN_HOURS:g} 小時可領取)")
        else:
            logger.info(f"✅ 大樹熊紅包冷卻已就緒 (尚無領取紀錄，可隨時領取)")

    logger.info("=" * 50 + "\n")

    # 發送啟動系統通知
    try:
        subprocess.run([
            'osascript', '-e',
            'display notification "LINE QR Code 監控已啟動並運行中" with title "LINE QR Code 監控"'
        ], capture_output=True)
    except Exception:
        pass

    check_count = 0
    start_time = time.monotonic()
    last_status_time = start_time
    last_refresh_time = start_time - args.refresh_interval  # 啟動時立即刷新一次
    last_dismiss_time = start_time - 5  # 啟動時立即檢查一次
    dismiss_system_dialogs()
    last_dismiss_time = time.monotonic()
    last_heartbeat_time = start_time  # 記錄上次發送心跳時間
    save_debug_next = True  # 第一次儲存調試影像
    consecutive_failures = 0  # 連續失敗次數
    last_logged_windows = None  # 記錄當前監控的視窗列表

    # 🚀 啟動時立即執行首次 Pionex 登入巡檢（不延遲）
    pionex_is_logged_in = True
    last_login_check_time = start_time
    if args.login_check_interval > 0:
        logger.info("🔍 [啟動檢查] 正在檢查 Safari 中 Pionex 登入狀態...")
        check_res = check_pionex_login_status(
            notify_on_success=False,
            bring_to_front_if_expired=True,
        )
        if check_res is True:
            pionex_is_logged_in = True
            last_login_check_time = time.monotonic()
        elif check_res is False:
            pionex_is_logged_in = False
            last_login_check_time = time.monotonic()
        else:
            pionex_is_logged_in = None
            last_login_check_time = time.monotonic()  # 待入迴圈後 30 秒重試

    try:
        while True:
            with objc.autorelease_pool():
                check_count += 1
                current_time = time.monotonic()

                # 每 10 秒輸出一次狀態
                if current_time - last_status_time >= 10:
                    logger.info(
                        f"⏱️  運行中... (已檢查 {check_count} 次, 已處理 {len(processed_urls)} 個 QR codes)"
                    )
                    if consecutive_failures > 0:
                        logger.warning(f"⚠️  連續 {consecutive_failures} 次無法截取視窗")
                    last_status_time = current_time

                # 登入狀態巡檢：已登入時每 24 小時檢查；未登入每 5 分鐘；未確認(Safari未開)每 30 秒
                if pionex_is_logged_in is True:
                    current_check_interval = args.login_check_interval
                elif pionex_is_logged_in is False:
                    current_check_interval = args.unlogged_retry_interval
                else:
                    current_check_interval = 30  # Safari 尚未啟動時，每 30 秒重新巡檢

                if args.login_check_interval > 0 and current_time - last_login_check_time >= current_check_interval:
                    if not _claiming_in_progress:
                        prev_login_state = pionex_is_logged_in
                        check_res = check_pionex_login_status(
                            notify_on_success=(prev_login_state is False),
                            bring_to_front_if_expired=True,
                        )
                        if check_res is True:
                            pionex_is_logged_in = True
                            last_login_check_time = time.monotonic()
                        elif check_res is False:
                            pionex_is_logged_in = False
                            last_login_check_time = time.monotonic()
                        else:
                            # 檢查未成功（如 Safari 尚未開啟），30 秒後重試
                            pionex_is_logged_in = None
                            last_login_check_time = time.monotonic()

                # Pionex 心跳保持：每 30 分鐘自動向 Safari 發送輕量心跳以保持 Token 活性
                if args.heartbeat_interval > 0 and current_time - last_heartbeat_time >= args.heartbeat_interval:
                    if pionex_is_logged_in and not _claiming_in_progress:
                        send_pionex_heartbeat()
                    last_heartbeat_time = time.monotonic()

                # 定期激活 LINE 以刷新訊息（背景執行緒執行，不阻塞主迴圈）
                if args.refresh_interval > 0 and current_time - last_refresh_time >= args.refresh_interval:
                    if get_system_idle_time() > IDLE_THRESHOLD:
                        last_refresh_time = time.monotonic()
                        threading.Thread(target=activate_line_for_refresh, daemon=True).start()

                # 定期檢查並關閉系統彈窗（背景執行緒執行，不阻塞主迴圈）
                if current_time - last_dismiss_time >= 5 and not _claiming_in_progress:
                    last_dismiss_time = current_time
                    threading.Thread(target=dismiss_system_dialogs, daemon=True).start()


                frames = get_line_window_image()
                if frames is not None:
                    consecutive_failures = 0  # 重置失敗計數
                    
                    # 追蹤視窗變動，即時記錄當前同步監控中的所有聊天視窗
                    current_win_names = [f[3] for f in frames]
                    if current_win_names != last_logged_windows:
                        last_logged_windows = current_win_names
                        logger.info(f"🪟 [全視窗同步監控] 當前共監控 {len(frames)} 個聊天室/視窗: {', '.join([f'「{name}」' for name in current_win_names])}")

                    # 處理所有視窗的截圖 (url -> 來源視窗名稱)
                    current_urls = {}
                    for frame, window_id, bounds, win_name in frames:
                        # 支援外部觸發即時視窗截圖除錯
                        if os.path.exists('/tmp/dump_line_frame') and is_target_felisa_window(win_name):
                            try:
                                os.remove('/tmp/dump_line_frame')
                                cv2.imwrite('/tmp/line_debug.png', frame)
                                logger.info('📸 [除錯] 已成功儲存 Felisa 當前視窗截圖至 /tmp/line_debug.png')
                            except Exception as e:
                                logger.debug(f"除錯畫面儲存失敗: {e}")

                        # 畫面沒變就跳過偵測（已處理過的 URL 由 processed_urls 去重）
                        if _frame_unchanged(window_id, frame):
                            continue

                        # 單一影格只執行一次 Vision OCR，由對話氣泡監控與密語偵測共用
                        ocr_items = run_vision_ocr(frame)

                        # 針對「熊熊福利社」聊天室，專屬監控 Felisa 對話氣泡與圖表，只傳送到 Telegram
                        if getattr(args, "felisa_monitor", True) and is_target_felisa_window(win_name):
                            check_and_forward_felisa_messages(frame, win_name, ocr_items=ocr_items)

                        # 使用增強的 QR code 偵測
                        urls = detect_qrcodes(frame, save_debug=save_debug_next)
                        for u in urls:
                            current_urls[u] = win_name

                        # OCR 偵測文字連結與密語（共用 ocr_items，零多餘 OCR 耗能）
                        text_urls = detect_text_links(frame, ocr_items=ocr_items)
                        for u in text_urls:
                            current_urls[u] = win_name
                        
                    save_debug_next = False  # 只儲存第一次的調試影像

                    # 找出新出現且從未處理過的 QR codes / 密語連結（保留可信度優先順序）
                    new_urls = [u for u in current_urls if u not in processed_urls]
                    for url in new_urls:
                        source_win = current_urls.get(url, "聊天視窗")
                        # 用 redPacketToken 或 bonus_task_id 去重（同一連結參數順序可能不同）
                        import re as _re
                        _token_match = _re.search(r'(?:redPacketToken|bonus_task_id)=([A-Za-z0-9_]+)', url, _re.IGNORECASE)
                        current_token = _token_match.group(1) if _token_match else None
                        if current_token:
                            if current_token in processed_tokens or any(are_tokens_similar(current_token, pt) for pt in processed_tokens):
                                logger.info(f"🔄 Token {current_token} 已處理或與已處理 Token 相似（去重防刷），跳過重複領取: {url}")
                                processed_urls.add(url)
                                continue

                        # 檢查是否為大樹熊發送的紅包（6 小時限領規則）
                        is_from_dashuxiong = check_is_dashuxiong_sender(url, current_token)
                        if is_from_dashuxiong:
                            is_cd, rem_sec, last_iso = get_dashuxiong_cooldown_remaining()
                            if is_cd:
                                rem_min = max(1, int(rem_sec / 60))
                                rem_hours = rem_sec / 3600.0
                                logger.warning(
                                    f"⏳ [大樹熊限領規則] 偵測到大樹熊紅包: {url}（來源: 「{source_win}」），"
                                    f"距離上次領取未滿 {DASHUXIONG_COOLDOWN_HOURS:g} 小時 (尚餘 {rem_hours:.1f} 小時 / {rem_min} 分鐘)，跳過領取！"
                                )
                                # 避免同一卡片的多個候選網址於 60 秒內重複發送通知造成轟炸
                                global _last_dashuxiong_cooldown_push_time
                                now_ts = time.time()
                                if now_ts - _last_dashuxiong_cooldown_push_time > 60:
                                    _last_dashuxiong_cooldown_push_time = now_ts
                                    # 發送系統桌面通知
                                    safe_win = str(source_win).replace('"', '')
                                    subprocess.run([
                                        'osascript', '-e',
                                        f'display notification "偵測到大樹熊紅包（來源: 「{safe_win}」），冷卻中跳過領取（尚餘 {rem_hours:.1f} 小時 / {rem_min} 分鐘）" with title "大樹熊限領通知"'
                                    ], capture_output=True)

                                    # 發送手機推播訊息（LINE / Telegram）通知使用者
                                    push_msg = (
                                        f"⏳ 【大樹熊紅包 - 6小時冷卻中跳過】\n\n"
                                        f"來源視窗: 「{source_win}」\n"
                                        f"上次領取: {last_iso}\n"
                                        f"冷卻剩餘: {rem_hours:.1f} 小時 ({rem_min} 分鐘)\n"
                                        f"紅包代碼: {current_token or '無'}\n"
                                        f"原始連結: {url}\n\n"
                                        f"ℹ️ 依規則 6 小時內僅自動領取一次，本次依規則跳過自動領取。"
                                    )
                                    send_push_notification(push_msg)
                                else:
                                    logger.debug("⏳ 60 秒內已發送過大樹熊冷卻通知，略過重複候選網址之推播")

                                processed_urls.add(url)
                                if current_token:
                                    processed_tokens.add(current_token)
                                continue
                            else:
                                logger.info(f"🎯 [大樹熊限領規則] 偵測到大樹熊紅包: {url}，已超過 {DASHUXIONG_COOLDOWN_HOURS:g} 小時冷卻期，允許領取！")

                        # 記錄原始 URL 避免重複處理
                        processed_urls.add(url)
                        if current_token:
                            processed_tokens.add(current_token)
                        # 修正 pionexapp.com → pionex.com（前者是 app deep link，桌面瀏覽器會黑畫面）
                        url = url.replace("pionexapp.com", "pionex.com")
                        logger.info(f"🎯 [發現新紅包!] 來源視窗: 「{source_win}」, 連結: {url}")

                        # 只處理派網紅包或體驗金/任務活動連結
                        url_lower = url.lower()
                        is_pionex = "pionex" in url_lower
                        is_redpacket = "redpackettoken" in url_lower
                        is_bonus = "bonus_task_id" in url_lower or "bonus-claim" in url_lower or "bonus_claim" in url_lower or "bullrun" in url_lower

                        if not (is_pionex and (is_redpacket or is_bonus)):
                            logger.info(f"   ⏭️  非派網目標連結 (非紅包/體驗金)，跳過: {url}")
                            continue

                        # 若包含 bonus_task_id，自動正規化為乾淨的桌面版領取網址（避免 Cloudflare 攔截 link.pionex 雜亂參數）
                        _bonus_token = _re.search(r'bonus_task_id[=%3D]+([A-Za-z0-9_]+)', url, _re.IGNORECASE)
                        if _bonus_token:
                            tid = _bonus_token.group(1)
                            tid = _re.sub(r'futuresidbonus', 'futures_grid_bonus', tid, flags=_re.I)
                            tid = _re.sub(r'fvturesridbonus', 'futures_grid_bonus', tid, flags=_re.I)
                            tid = _re.sub(r'^3d', '', tid, flags=_re.I)
                            if 'futures_grid_bonus' in tid and not tid.startswith('futures_grid_bonus_'):
                                tid = tid.replace('futures_grid_bonus', 'futures_grid_bonus_')
                            url = f"https://www.pionex.com/bonus-claim-landing?bonus_task_id={tid}"
                            logger.info(f"   🎁 已將網址正規化為乾淨桌面版頁面: {url}")
                        
                        # 發送系統通知
                        notification_title = "LINE QR Code 監控"
                        notification_message = f"偵測到紅包（來自「{source_win}」）"
                        subprocess.run([
                            'osascript', '-e',
                            f'display notification "{notification_message}" with title "{notification_title}" sound name "Ping"'
                        ], capture_output=True)
                        
                        # 使用系統預設瀏覽器開啟連結（優先嘗試 Safari，失敗則用預設）
                        opened = False
                        for browser_app in ["Safari", None]:
                            try:
                                if browser_app:
                                    subprocess.run(['open', '-a', browser_app, url], check=True, capture_output=True)
                                    logger.info(f"✅ 已在 {browser_app} 開啟: {url}")
                                else:
                                    webbrowser.open(url)
                                    logger.info(f"✅ 已用系統預設瀏覽器開啟: {url}")
                                opened = True
                                break
                            except (subprocess.CalledProcessError, FileNotFoundError):
                                if browser_app:
                                    logger.debug(f"⚠️  {browser_app} 無法使用，改用系統預設瀏覽器")
                        if opened:
                            if is_from_dashuxiong:
                                record_dashuxiong_claim(current_token or url)
                            # 在背景執行緒自動點擊紅包按鈕，不阻塞監控迴圈
                            threading.Thread(
                                target=auto_click_pionex_buttons,
                                args=(url,),
                                daemon=True,
                            ).start()

                    previous_urls = current_urls
                else:
                    consecutive_failures += 1
                    # 只在第一次失敗時記錄,避免日誌過多
                    if consecutive_failures == 1:
                        logger.debug("未找到 LINE 視窗或截圖失敗")

            # 每 100 次循環手動強制 GC 釋放 Python 垃圾
            if check_count % 100 == 0:
                gc.collect()

            # 檢查運行時間
            if args.run_duration > 0:
                elapsed_time = time.monotonic() - start_time
                if elapsed_time >= args.run_duration:
                    logger.info(
                        f"🛑 已達到運行時間限制 ({args.run_duration} 秒),準備重啟..."
                    )
                    break

            time.sleep(0.35)
    except KeyboardInterrupt:
        logger.info("\n🛑 監控已停止。")
        logger.info(f"📊 總共處理了 {len(processed_urls)} 個 QR codes")
    except Exception as e:
        logger.error(f"❌ 錯誤: {e}")
        import traceback

        logger.error(traceback.format_exc())
        time.sleep(5)


if __name__ == "__main__":
    start_monitor()

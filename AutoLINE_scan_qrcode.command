#!/Users/sean/.asdf/installs/python/3.11.0/bin/python3
# -*- coding: utf-8 -*-
# Version: 2.6

import os
import sys
import time
import webbrowser
import subprocess
import logging
import argparse
import glob
import tempfile
import threading
from datetime import datetime

# ────────────────────────────────────────────
# 自動點擊紅包設定（可自行調整）
# ────────────────────────────────────────────
AUTOCLICK_PAGE_LOAD_WAIT   = 2.0   # 開啟瀏覽器後等待頁面載入的秒數
AUTOCLICK_AFTER_CLAIM_WAIT = 0.8   # 點完「立即領取紅包」後等待「開」按鈕出現的秒數
AUTOCLICK_RETRY_INTERVAL   = 0.2   # 找不到按鈕時每次重試的間隔秒數
AUTOCLICK_MAX_RETRIES      = 10    # 每個按鈕最多重試次數
MONITOR_RESTART_INTERVAL   = 3600  # 自動重啟間隔秒數（預設 3600 = 每小時）
# ────────────────────────────────────────────

# 修正 zbar 系統路徑
os.environ["DYLD_LIBRARY_PATH"] = "/opt/homebrew/opt/zbar/lib:" + os.environ.get(
    "DYLD_LIBRARY_PATH", ""
)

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
    default=0,
    help="保留最近 N 個日誌檔案 (預設: 0 = 保留全部)",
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
    default=30,
    help="每 N 秒短暫激活 LINE 以刷新訊息 (預設: 30, 0 = 停用)",
)
args = parser.parse_args()

# 設定 logging
script_dir = os.path.dirname(os.path.abspath(__file__))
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

try:
    import Quartz
    import cv2
    import numpy as np
    from pyzbar.pyzbar import decode, ZBarSymbol
except ImportError as e:
    logger.info(f"📦 正在安裝必要套件... (錯誤: {e})")
    subprocess.check_call(
        [
            sys.executable,
            "-m",
            "pip",
            "install",
            "opencv-python",
            "pyzbar",
            "pyobjc-framework-Quartz",
            "numpy",
        ]
    )
    logger.info("✅ 安裝完成,重新載入模組...")
    try:
        import Quartz
        import cv2
        import numpy as np
        from pyzbar.pyzbar import decode, ZBarSymbol

        logger.info("✅ 模組載入成功!")
    except ImportError as e2:
        logger.error(f"❌ 模組載入失敗: {e2}")
        logger.error("💡 提示:pyzbar 需要系統安裝 zbar 函式庫")
        logger.error("   請執行: brew install zbar")
        sys.exit(1)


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


def _capture_window_by_id(window_id):
    """用 Quartz API 直接截取指定視窗（即使被遮住也能截取）"""
    try:
        image_ref = Quartz.CGWindowListCreateImage(
            Quartz.CGRectNull,
            Quartz.kCGWindowListOptionIncludingWindow,
            window_id,
            Quartz.kCGWindowImageBoundsIgnoreFraming,
        )
        if image_ref is None:
            return None

        width = Quartz.CGImageGetWidth(image_ref)
        height = Quartz.CGImageGetHeight(image_ref)
        if width < 10 or height < 10:
            return None

        # 直接從 CGImage raw data 轉換為 numpy array（避免 AppKit 主線程問題）
        import numpy as np
        bytes_per_row = Quartz.CGImageGetBytesPerRow(image_ref)
        data_provider = Quartz.CGImageGetDataProvider(image_ref)
        raw_data = Quartz.CGDataProviderCopyData(data_provider)
        if raw_data is None:
            return None

        buf = np.frombuffer(raw_data, dtype=np.uint8)
        buf = buf.reshape((height, bytes_per_row))
        # macOS CGImage: BGRA format (kCGImageByteOrder32Little + AlphaPremultipliedFirst)
        # 取前 width*4 bytes 每行，reshape 成 (H, W, 4)，取 BGR 三通道
        img = buf[:, :width * 4].reshape((height, width, 4))[:, :, :3].copy()
        return img
    except Exception as e:
        logger.debug(f"視窗截取失敗 (wid={window_id}): {e}")
        return None


def get_line_window_image():
    """截取 LINE 視窗畫面（直接截取指定視窗，即使被遮住也能截取）
    回傳 list of (frame, window_id, bounds) 或 None"""
    try:
        options = Quartz.kCGWindowListOptionAll
        window_list = Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID)

        line_windows = []
        for window in window_list:
            owner = window.get("kCGWindowOwnerName", "")
            if "LINE" in owner:
                bounds = window.get("kCGWindowBounds", {})
                if bounds.get("Width", 0) > 300 and bounds.get("Height", 0) > 300:
                    line_windows.append({
                        "window_id": window.get("kCGWindowNumber", 0),
                        "name": window.get("kCGWindowName", ""),
                        "bounds": bounds,
                    })

        if not line_windows:
            return None

        all_frames = []
        for window_info in line_windows:
            logger.debug(f"掃描 LINE 視窗: {window_info['name']}")
            frame = _capture_window_by_id(window_info["window_id"])
            if frame is not None:
                all_frames.append((frame, window_info["window_id"], window_info["bounds"]))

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


def start_caffeinate():
    """啟動 caffeinate 防止系統與螢幕進入睡眠模式"""
    try:
        pid = os.getpid()
        subprocess.Popen(['caffeinate', '-dim', '-w', str(pid)])
        logger.info('⚡ 已啟動 caffeinate 防止系統與螢幕進入睡眠模式')
    except Exception as e:
        logger.warning(f'⚠️  啟動 caffeinate 失敗: {e}')


_last_idle_query_time = 0.0
_cached_idle_time = 0.0

def get_system_idle_time(force=False):
    """取得 macOS 系統閒置時間（秒），使用快取優化以降低 CPU 使用率"""
    global _last_idle_query_time, _cached_idle_time
    current_time = time.monotonic()
    if not force and current_time - _last_idle_query_time < 5.0:
        return _cached_idle_time
    try:
        cmd = "ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print $NF/1000000000; exit}'"
        result = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=2)
        idle_time = float(result.stdout.strip())
        _cached_idle_time = idle_time
        _last_idle_query_time = current_time
        return idle_time
    except Exception:
        return 0.0


def is_line_window_match(window, exclude_main=False):
    """判斷視窗是否為 LINE 的主視窗或聊天視窗，排除圖片檢視器與小型彈出元件"""
    owner = window.get('kCGWindowOwnerName', '')
    if 'LINE' not in owner:
        return False
    bounds = window.get('kCGWindowBounds', {})
    w = bounds.get('Width', 0)
    h = bounds.get('Height', 0)
    title = window.get('kCGWindowName', '')
    if 300 < w < 500 and h > 300:
        if exclude_main:
            if not title or title == 'LINE':
                return False
        return True
    return False


def click_and_scroll_line_window(window):
    """結合點擊標題列與滾動對話框至底部，僅需移動與還原一次滑鼠"""
    if not window:
        return
    bounds = window.get('kCGWindowBounds', {})
    title = window.get('kCGWindowName', '')
    if not bounds:
        return

    try:
        current_event = Quartz.CGEventCreate(None)
        current_pos = Quartz.CGEventGetLocation(current_event)

        win_x = bounds.get('X', 0)
        win_y = bounds.get('Y', 0)
        win_w = bounds.get('Width', 0)
        win_h = bounds.get('Height', 0)

        if title:
            logger.info(f"⬆️  將視窗「{title}」升至最上層以防遮擋 (不激活 LINE，保持未讀)")
            try:
                escaped_title = title.replace('"', '\\"')
                cmd_raise = f'tell application "System Events" to tell process "LINE" to perform action "AXRaise" of window "{escaped_title}"'
                subprocess.run(['osascript', '-e', cmd_raise], check=True, timeout=2)
                time.sleep(0.05)
            except Exception as ae:
                logger.debug(f"AppleScript 提升視窗失敗: {ae}")

        center_x = int(win_x + win_w / 2)
        center_y = int(win_y + win_h / 2)

        logger.info(f"🖱️  模擬滾輪向下捲動以確保對話到最底部 (Hover 滾動)：螢幕邏輯({center_x},{center_y})")

        # Move to center
        move_to_center = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (center_x, center_y), Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, move_to_center)
        time.sleep(0.05)

        # Scroll DOWN 15 times
        scroll_delta = -30
        for _ in range(15):
            scroll = Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitLine, 1, scroll_delta)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, scroll)
            time.sleep(0.03)

        time.sleep(0.05)

        # Restore mouse
        restore = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (current_pos.x, current_pos.y), Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, restore)
    except Exception as e:
        logger.warning(f"⚠️  結合提升與滾動操作失敗: {e}")


def activate_line_for_refresh():
    """透過模擬背景滑鼠懸停與滾動來刷新背景 LINE 訊息，不點擊、不激活且不置頂以防已讀"""
    options = Quartz.kCGWindowListOptionAll
    window_list = Quartz.CGWindowListCopyWindowInfo(options, Quartz.kCGNullWindowID)
    chat_windows = []
    for window in window_list:
        if is_line_window_match(window, exclude_main=True):
            chat_windows.append(window)

    if not chat_windows:
        return False

    try:
        current_event = Quartz.CGEventCreate(None)
        current_pos = Quartz.CGEventGetLocation(current_event)

        for window in chat_windows:
            bounds = window.get('kCGWindowBounds', {})
            title = window.get('kCGWindowName', '')
            if not bounds:
                continue

            win_x = bounds.get('X', 0)
            win_y = bounds.get('Y', 0)
            win_w = bounds.get('Width', 0)
            win_h = bounds.get('Height', 0)

            center_x = int(win_x + win_w / 2)
            center_y = int(win_y + win_h / 2)

            logger.info(f"🖱️  Hover 滾動刷新背景 LINE 視窗 「{title}」 (不點擊以保持未讀)：螢幕邏輯({center_x},{center_y})")

            # Move mouse
            move = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (center_x, center_y), Quartz.kCGMouseButtonLeft)
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, move)
            time.sleep(0.03)

            # Scroll
            scroll_delta = -10
            for _ in range(5):
                scroll = Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitLine, 1, scroll_delta)
                Quartz.CGEventPost(Quartz.kCGHIDEventTap, scroll)
                time.sleep(0.02)

            time.sleep(0.03)

        # Restore mouse
        restore = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (current_pos.x, current_pos.y), Quartz.kCGMouseButtonLeft)
        Quartz.CGEventPost(Quartz.kCGHIDEventTap, restore)
        return True
    except Exception as e:
        logger.debug(f"懸停與滾動刷新失敗: {e}")
        return False


# 載入 Vision framework（macOS 原生 OCR）
try:
    import objc as _objc
    _objc.loadBundle('Vision', bundle_path='/System/Library/Frameworks/Vision.framework', module_globals=globals())
    _VISION_AVAILABLE = True
    logger.info("✅ Vision OCR 已載入")
except Exception as e:
    _VISION_AVAILABLE = False
    logger.warning(f"⚠️  Vision OCR 無法載入: {e}")


def detect_text_links(window_id, bounds):
    """用 Vision OCR 偵測 LINE 視窗中的 Pionex 文字連結，回傳 (url_text, click_x, click_y) 列表。
    click_x/click_y 為螢幕邏輯座標。"""
    if not _VISION_AVAILABLE:
        return []

    try:
        img_ref = Quartz.CGWindowListCreateImage(
            Quartz.CGRectNull,
            Quartz.kCGWindowListOptionIncludingWindow,
            window_id,
            Quartz.kCGWindowImageBoundsIgnoreFraming,
        )
        if img_ref is None:
            logger.info(f"   ❌ OCR 截圖失敗 (wid={window_id})")
            return []

        width = Quartz.CGImageGetWidth(img_ref)
        height = Quartz.CGImageGetHeight(img_ref)
        if width < 10 or height < 10:
            return []

        request = VNRecognizeTextRequest.alloc().init()
        request.setRecognitionLevel_(1)  # accurate
        request.setRecognitionLanguages_(['en', 'zh-Hant'])

        handler = VNImageRequestHandler.alloc().initWithCGImage_options_(img_ref, None)
        success = handler.performRequests_error_([request], None)
        if not success:
            logger.info(f"   ❌ OCR 辨識失敗 (wid={window_id})")
            return []

        results = request.results()
        if not results:
            logger.info(f"   ⚪ OCR 無文字結果 (wid={window_id})")
            return []

        found_links = []
        win_x = bounds.get("X", 0)
        win_y = bounds.get("Y", 0)
        win_w = bounds.get("Width", 0)
        win_h = bounds.get("Height", 0)

        logger.info(f"   🔍 OCR 掃描: \"{window_id}\"")
        for obs in results:
            text = obs.topCandidates_(1)[0].string()
            
            text_clean = text.replace(" ", "").lower()
            
            is_match = False
            pionex_variations = ['pionex', '10nex', 'plonex', 'pioncx', 'ploncx']
            if any(var in text_clean for var in pionex_variations):
                if 'link.pionex' in text_clean or any(ext in text_clean for ext in ['.com/', '.cc/', '.sg/', '/t/']):
                    is_match = True
                elif text_clean.startswith('http') and '/' in text_clean:
                    is_match = True
            # 直接匹配含 redPacketToken 的文字（即使 pionex 被 OCR 誤讀）
            if not is_match and 'redpackettoken=' in text_clean:
                is_match = True

            if is_match:
                bbox = obs.boundingBox()
                cx = win_x + (bbox.origin.x + bbox.size.width / 2) * win_w
                cy = win_y + (1 - bbox.origin.y - bbox.size.height / 2) * win_h
                logger.info(f"   🎯 OCR 連結: \"{text[:60]}\" → 螢幕({int(cx)},{int(cy)})")
                found_links.append((text, int(cx), int(cy), bbox.origin.y))

        if found_links:
            found_links.sort(key=lambda x: x[3])  # sort by vision_y ascending
            text, cx, cy, _ = found_links[0]
            return [(text, cx, cy)]
        return []
    except Exception as e:
        logger.info(f"   ❌ OCR 例外: {e}")
        return []


def extract_pionex_url(ocr_text):
    """從 OCR 辨識的文字中提取 Pionex 紅包連結，回傳正規化 URL 或 None。
    OCR 可能帶空格或辨識錯誤，用 regex 提取 redPacketToken 後重組 URL。"""
    import re
    import urllib.parse
    text = ocr_text.replace(" ", "")
    # 嘗試提取 redPacketToken
    m = re.search(r'redPacketToken=([A-Za-z0-9]+)', text)
    if not m:
        return None
    token = m.group(1)
    # 嘗試提取 referral
    r = re.search(r'referral=([A-Za-z0-9_]+)', text)
    referral = r.group(1) if r else ""
    # 重組標準 URL
    inner = f"https://www.pionex.com/zh-TW/red-packet"
    params = {"url": inner, "page": "RedPacket", "redPacketToken": token}
    if referral:
        params["referral"] = referral
    url = "https://link.pionex.com/?" + urllib.parse.urlencode(params)
    return url


def click_link_in_line(link_x, link_y, window_id=None):
    """在 LINE 視窗中點擊文字連結（螢幕邏輯座標）"""
    try:
        if window_id:
            img_ref = Quartz.CGWindowListCreateImage(
                Quartz.CGRectNull,
                Quartz.kCGWindowListOptionIncludingWindow,
                window_id,
                Quartz.kCGWindowImageBoundsIgnoreFraming,
            )
            if img_ref:
                w = Quartz.CGImageGetWidth(img_ref)
                h = Quartz.CGImageGetHeight(img_ref)
                bpr = Quartz.CGImageGetBytesPerRow(img_ref)
                provider = Quartz.CGImageGetDataProvider(img_ref)
                raw = Quartz.CGDataProviderCopyData(provider)
                import numpy as np
                arr = np.frombuffer(raw, dtype=np.uint8).reshape((h, bpr))
                arr = arr[:, :w*4].reshape((h, w, 4))[:, :, :3].copy()
                options_q = Quartz.kCGWindowListOptionIncludingWindow
                winfo = Quartz.CGWindowListCopyWindowInfo(options_q, window_id)
                if winfo and len(winfo) > 0:
                    bounds = winfo[0].get("kCGWindowBounds", {})
                    win_x = bounds.get("X", 0)
                    win_y = bounds.get("Y", 0)
                    mark_x = int((link_x - win_x) * 2)
                    mark_y = int((link_y - win_y) * 2)
                    import cv2
                    cv2.circle(arr, (mark_x, mark_y), 20, (0, 0, 255), 3)
                    cv2.line(arr, (mark_x-30, mark_y), (mark_x+30, mark_y), (0, 0, 255), 2)
                    cv2.line(arr, (mark_x, mark_y-30), (mark_x, mark_y+30), (0, 0, 255), 2)
                    debug_path = os.path.join(logs_dir, "debug_click_position.png")
                    cv2.imwrite(debug_path, arr)
                    logger.info(f"   💾 debug 截圖已存: {debug_path}")
    except Exception as e:
        logger.debug(f"debug 截圖失敗: {e}")

    try:
        subprocess.run(
            ['osascript', '-e', 'tell application "LINE" to activate'],
            timeout=3, capture_output=True
        )
        time.sleep(0.5)
    except Exception:
        pass

    logger.info(f"   🖱️  點擊 LINE 連結：螢幕邏輯({link_x},{link_y})")
    
    move = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (link_x, link_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, move)
    time.sleep(0.1)
    
    down = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseDown, (link_x, link_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, down)
    time.sleep(0.05)
    
    up = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventLeftMouseUp, (link_x, link_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, up)


PROCESSED_URLS_FILE = os.path.join(script_dir, "processed_urls.txt")

def load_processed_urls():
    urls = set()
    if os.path.exists(PROCESSED_URLS_FILE):
        try:
            with open(PROCESSED_URLS_FILE, "r", encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if line:
                        urls.add(line)
        except Exception as e:
            logger.warning(f"⚠️  載入已處理連結記錄失敗: {e}")
    return urls

def save_processed_url(url):
    try:
        with open(PROCESSED_URLS_FILE, "a", encoding="utf-8") as f:
            f.write(url + "\n")
    except Exception as e:
        logger.warning(f"⚠️  儲存已處理連結記錄失敗: {e}")


def detect_qrcodes(frame, save_debug=False):
    """偵測 QR codes,支援多種影像處理方法"""
    all_urls = set()

    # 先嘗試原始彩色影像
    decoded_objs = decode(frame, symbols=[ZBarSymbol.QRCODE])
    if decoded_objs:
        logger.info(f"   ✅ 原始影像偵測到 {len(decoded_objs)} 個 QR codes")
        for obj in decoded_objs:
            all_urls.add(obj.data.decode("utf-8"))
        # 如果原始影像就偵測到了，直接返回（早期退出優化）
        return all_urls

    # 嘗試前處理後的影像
    processed_frames = preprocess_image(frame)
    for i, processed in enumerate(processed_frames):
        decoded_objs = decode(processed, symbols=[ZBarSymbol.QRCODE])
        if decoded_objs:
            logger.info(
                f"   ✅ 前處理方法 {i+1} 偵測到 {len(decoded_objs)} 個 QR codes"
            )
            for obj in decoded_objs:
                all_urls.add(obj.data.decode("utf-8"))
            # 找到 QR code 後立即返回（早期退出優化）
            return all_urls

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

    return all_urls


BROWSER_NAMES = [
    "Dia", "Google Chrome", "Chrome", "Safari", "Firefox",
    "Arc", "Brave Browser", "Microsoft Edge", "Opera", "Vivaldi",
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

    candidates = sorted(priority, reverse=True) + sorted(fallback, reverse=True)
    if not candidates:
        return None, None, None

    for _, bounds, owner, title, wid in candidates:
        img = _capture_window_by_id(wid)
        if img is not None:
            logger.info(f"   🪟 瀏覽器視窗: {owner} 「{title[:30]}」 ({int(bounds.get('Width',0))}x{int(bounds.get('Height',0))})")
            return img, bounds, owner

    return None, None, None


def get_display_scale_factor():
    """偵測顯示器縮放比例（一般螢幕=1，Retina=2）"""
    _, scale = _take_fullscreen()
    return scale


def find_template_multiscale(screenshot, template_path, threshold=0.80, scales=None):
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


def click_in_browser_window(win_x, win_y, bounds, scale_factor, browser_name="Dia"):
    """在瀏覽器視窗內的物理座標換算為螢幕邏輯座標，用 CGEvent 點擊（比 osascript 更可靠）"""
    # 確保點擊時使用者已經閒置 >= 3.0 秒
    while True:
        realtime_idle = get_system_idle_time(force=True)
        if realtime_idle >= 3.0:
            break
        logger.info(f"⏳ 準備點擊瀏覽器按鈕，但偵測到使用者活躍 (閒置 {realtime_idle:.1f} 秒 < 3.0 秒)，等待中...")
        time.sleep(0.5)

    # 先確保瀏覽器在最前面
    try:
        subprocess.run(
            ['osascript', '-e', f'tell application "{browser_name}" to activate'],
            timeout=3, capture_output=True
        )
        time.sleep(0.3)
    except Exception:
        pass

    log_x = int(bounds.get("X", 0) + win_x / scale_factor)
    log_y = int(bounds.get("Y", 0) + win_y / scale_factor)
    logger.info(f"   🖱️  點擊：視窗物理({win_x},{win_y}) → 螢幕邏輯({log_x},{log_y})")

    move = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, (log_x, log_y), Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, move)
    time.sleep(0.05)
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
    except Exception as e:
        logger.debug(f"儲存除錯截圖失敗: {e}")


def auto_click_pionex_buttons(target_url=""):
    """開啟瀏覽器後自動點擊「立即領取紅包」和「開」按鈕"""
    script_dir = os.path.dirname(os.path.abspath(__file__))
    template_claim = os.path.join(script_dir, "templates", "btn_claim.png")
    template_open = os.path.join(script_dir, "templates", "btn_open.png")

    if not os.path.exists(template_claim) or not os.path.exists(template_open):
        logger.warning("⚠️  找不到按鈕模板圖片 (templates/)，跳過自動點擊")
        return

    scale = get_display_scale_factor()
    logger.info(f"📺 顯示縮放: {scale}x")
    logger.info(f"⏳ 等待紅包頁面載入 ({AUTOCLICK_PAGE_LOAD_WAIT}秒)...")
    time.sleep(AUTOCLICK_PAGE_LOAD_WAIT)

    # 第一步：點擊「立即領取紅包」
    claimed = False
    for attempt in range(AUTOCLICK_MAX_RETRIES):
        win_img, bounds, browser_name = get_browser_window_screenshot(target_url)
        if win_img is None:
            logger.debug(f"   第 {attempt + 1} 次：找不到瀏覽器視窗")
            time.sleep(AUTOCLICK_RETRY_INTERVAL)
            continue

        match = find_template_multiscale(win_img, template_claim, scales=[0.7, 0.8, 0.9, 1.0, 1.1, 1.2])
        if match:
            save_debug_screenshot(win_img, "claim_found", template_claim, match)
            logger.info(f"✅ 在 {browser_name} 找到「立即領取紅包」按鈕，正在點擊...")
            click_in_browser_window(match[0], match[1], bounds, scale, browser_name)
            claimed = True
            break

        if attempt == 0:
            save_debug_screenshot(win_img, "claim_notfound")
        logger.info(f"   第 {attempt + 1} 次未找到「立即領取紅包」（頁面可能仍在載入）")
        time.sleep(AUTOCLICK_RETRY_INTERVAL)

    if not claimed:
        logger.warning("⚠️  未找到「立即領取紅包」按鈕，停止自動領取")
        return

    # 第二步：等待彈窗出現後點擊「開」
    logger.info(f"⏳ 等待「開」按鈕出現 ({AUTOCLICK_AFTER_CLAIM_WAIT}秒)...")
    time.sleep(AUTOCLICK_AFTER_CLAIM_WAIT)

    for attempt in range(AUTOCLICK_MAX_RETRIES):
        win_img, bounds, browser_name = get_browser_window_screenshot(target_url)
        if win_img is None:
            time.sleep(AUTOCLICK_RETRY_INTERVAL)
            continue

        match = find_template_multiscale(win_img, template_open, scales=[0.8, 0.9, 1.0, 1.1, 1.2])
        if match:
            save_debug_screenshot(win_img, "open_found", template_open, match)
            logger.info(f"✅ 在 {browser_name} 找到「開」按鈕，正在點擊...")
            click_in_browser_window(match[0], match[1], bounds, scale, browser_name)
            logger.info("🎉 紅包已自動領取完成！")
            return

        if attempt == 0:
            save_debug_screenshot(win_img, "open_notfound")
        logger.info(f"   第 {attempt + 1} 次未找到「開」按鈕")
        time.sleep(AUTOCLICK_RETRY_INTERVAL)

    logger.warning("⚠️  未找到「開」按鈕")


def start_monitor():
    previous_urls = set()
    processed_urls = load_processed_urls()
    logger.info("\n" + "=" * 50)
    logger.info("🚀 LINE QR Code 自動偵測監控已啟動 (v2.6)")
    logger.info(f" 日誌檔案: {log_file}")
    logger.info("📍 已自動處理 Retina 螢幕解析度")
    logger.info("🔧 使用多種影像前處理方法提高辨識率")
    logger.info("⚡ 每 0.5 秒檢查一次,快速反應")
    if args.refresh_interval > 0:
        logger.info(f"🔄 每 {args.refresh_interval} 秒自動激活 LINE 刷新訊息")
    else:
        logger.info("⚠️  已停用自動刷新 LINE (LINE 需在前台才能更新訊息)")
    if args.run_duration > 0:
        logger.info(f"⏱️  設定運行時間限制: {args.run_duration} 秒")
    logger.info("⏱️  截圖超時設定: 3 秒")
    logger.info("=" * 50 + "\n")

    check_count = 0
    start_time = time.monotonic()
    last_status_time = start_time
    last_refresh_time = start_time - args.refresh_interval  # 啟動時立即刷新一次
    save_debug_next = True  # 第一次儲存調試影像
    consecutive_failures = 0  # 連續失敗次數

    try:
        while True:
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

            # 定期激活 LINE 以刷新訊息（解決 LINE 在背景時訊息卡住問題）
            if args.refresh_interval > 0:
                idle_time = get_system_idle_time()
                is_idle_state = idle_time > 10.0
                if is_idle_state:
                    if current_time - last_refresh_time >= args.refresh_interval:
                        activate_line_for_refresh()
                        last_refresh_time = time.monotonic()
                else:
                    # 使用者活躍中，暫停背景刷新並重置計時器，等使用者閒置後重新計算間隔
                    last_refresh_time = current_time

            frames = get_line_window_image()
            if frames is not None:
                consecutive_failures = 0  # 重置失敗計數
                
                # 處理所有視窗的截圖
                current_urls = set()
                for frame, window_id, bounds in frames:
                    # 使用增強的 QR code 偵測
                    urls = detect_qrcodes(frame, save_debug=save_debug_next)
                    current_urls.update(urls)

                    # OCR 偵測文字連結
                    text_links = detect_text_links(window_id, bounds)
                    for ocr_text, cx, cy in text_links:
                        pionex_url = extract_pionex_url(ocr_text)
                        if pionex_url:
                            logger.info(f"🔗 OCR 偵測到 Pionex 連結: {pionex_url}")
                            current_urls.add(pionex_url)
                    
                save_debug_next = False  # 只儲存第一次的調試影像

                # 找出新出現且從未處理過的 QR codes
                new_urls = current_urls - processed_urls
                for url in new_urls:
                    logger.info(f"🎯 偵測到新連結: {url}")
                    
                    # 發送系統通知
                    notification_title = "LINE QR Code 監控"
                    notification_message = f"偵測到 QR Code"
                    subprocess.run([
                        'osascript', '-e',
                        f'display notification "{notification_message}" with title "{notification_title}"'
                    ], capture_output=True)
                    
                    # 使用系統預設瀏覽器開啟連結（優先嘗試 Zen，失敗則用預設）
                    opened = False
                    for browser_app in ["Dia", None]:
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
                        # 在背景執行緒自動點擊紅包按鈕，不阻塞監控迴圈
                        threading.Thread(
                            target=auto_click_pionex_buttons,
                            args=(url,),
                            daemon=True,
                        ).start()
                    processed_urls.add(url)

                previous_urls = current_urls
            else:
                consecutive_failures += 1
                # 只在第一次失敗時記錄,避免日誌過多
                if consecutive_failures == 1:
                    logger.debug("未找到 LINE 視窗或截圖失敗")

            # 檢查運行時間
            if args.run_duration > 0:
                elapsed_time = time.monotonic() - start_time
                if elapsed_time >= args.run_duration:
                    logger.info(
                        f"🛑 已達到運行時間限制 ({args.run_duration} 秒),準備重啟..."
                    )
                    break

            time.sleep(0.5)
    except KeyboardInterrupt:
        logger.info("\n🛑 監控已停止。")
        logger.info(f"📊 總共處理了 {len(processed_urls)} 個 QR codes")
    except Exception as e:
        logger.error(f"❌ 錯誤: {e}")
        import traceback

        logger.error(traceback.format_exc())
        time.sleep(5)


if __name__ == "__main__":
    # 啟動 caffeinate 防止睡眠
    start_caffeinate()

    # 自動重啟模式：每 MONITOR_RESTART_INTERVAL 秒重啟一次
    RESTART_INTERVAL = MONITOR_RESTART_INTERVAL
    
    # 如果沒有指定 run-duration，則使用自動重啟模式
    if args.run_duration == 0:
        logger.info(f"🔄 啟用自動重啟模式：每 {MONITOR_RESTART_INTERVAL // 60} 分鐘重啟一次")
        restart_count = 0
        
        while True:
            restart_count += 1
            logger.info(f"\n{'='*50}")
            logger.info(f"🔄 第 {restart_count} 次啟動")
            logger.info(f"{'='*50}\n")
            
            # 發送啟動通知
            notification_title = "LINE QR Code 監控"
            notification_message = f"監控已啟動"
            subprocess.run([
                'osascript', '-e',
                f'display notification "{notification_message}" with title "{notification_title}"'
            ], capture_output=True)
            
            # 設定本次運行時間為 30 分鐘
            args.run_duration = RESTART_INTERVAL
            
            try:
                start_monitor()
            except Exception as e:
                logger.error(f"❌ 監控過程發生錯誤: {e}")
                import traceback
                logger.error(traceback.format_exc())
            
            # 發送系統通知
            notification_title = "LINE QR Code 監控"
            notification_message = f"重啟..."
            subprocess.run([
                'osascript', '-e',
                f'display notification "{notification_message}" with title "{notification_title}"'
            ], capture_output=True)
            
            # 重啟前等待 2 秒
            logger.info("⏳ 2 秒後重啟...")
            time.sleep(2)
            
            # 重置 run_duration 以便下次循環
            args.run_duration = 0
    else:
        # 使用者指定了 run-duration，只執行一次
        start_monitor()

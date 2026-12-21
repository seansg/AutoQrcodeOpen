#!/usr/bin/env python3
"""
vm_notification_forwarder.py
在 VirtualBuddy VM 中執行：
1. 自動偵測是否在 VM 內執行（若在實體 Mac 執行則完全自動停用，0 開銷）。
2. 背景偵測 VM 右上角「通知中心」的 LINE 系統通知橫幅（支援多張堆疊橫幅與綠色圖示辨識），
   並鏡像轉發至實體 Mac mini 的共享佇列目錄。
3. 提供 forward_notification_to_host() 供其他腳本呼叫。
"""

import os
import sys
import time
import json
import uuid
import re
import threading
import subprocess
import logging
import gc
import urllib.request
import urllib.error
import urllib.parse
from contextlib import nullcontext

try:
    import objc
    import Quartz
    import Foundation
    import cv2
    import numpy as np
    import Vision
    import Cocoa
    _VISION_AVAILABLE = True
    _autorelease_pool = objc.autorelease_pool
except ImportError:
    _VISION_AVAILABLE = False
    _autorelease_pool = nullcontext

logger = logging.getLogger("VMNotifyForwarder")

# 實體機共享佇列目錄
SHARED_HOST_DIR = "/Users/virtual/Desktop/VirtualBuddyShared/VirtualBuddyHostShare/host_notifier/queue"

# 快取 VM 判斷結果，避免重複執行 sysctl
_IS_VM_CACHED = None
_LAST_PERM_WARN_TIME = 0.0


def _load_env_fallback():
    """若獨立匯入本模組時尚未載入 .env，補讀同目錄下的 .env（僅補齊遠端推播相關變數）"""
    if "REMOTE_NOTIFY_URLS" in os.environ:
        return
    env_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
    if not os.path.exists(env_path):
        return
    try:
        with open(env_path, "r", encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                k, v = k.strip(), v.strip().strip("'\"")
                if k in ("REMOTE_NOTIFY_URLS", "REMOTE_NOTIFY_TOKEN") and k not in os.environ:
                    os.environ[k] = v
    except Exception:
        pass


def get_remote_notify_urls() -> list:
    """從環境變數 REMOTE_NOTIFY_URLS 讀取遠端接收端 URL 清單（逗號分隔，如 http://100.x.x.x:18765/notify）"""
    _load_env_fallback()
    raw = os.environ.get("REMOTE_NOTIFY_URLS", "").strip()
    if not raw:
        return []
    urls = []
    for item in raw.split(","):
        u = item.strip()
        if not u:
            continue
        if not u.startswith(("http://", "https://")):
            u = f"http://{u}"
        if not urllib.parse.urlparse(u).path or urllib.parse.urlparse(u).path == "/":
            u = u.rstrip("/") + "/notify"
        urls.append(u)
    return urls


def _post_to_remote_hosts(payload: dict):
    """非同步將通知 JSON 以 HTTP POST 推送至遠端裝置（如透過 Tailscale 連線的 MBP）"""
    urls = get_remote_notify_urls()
    if not urls:
        return
    token = os.environ.get("REMOTE_NOTIFY_TOKEN", "").strip()
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    headers = {"Content-Type": "application/json; charset=utf-8"}
    if token:
        headers["X-Notify-Token"] = token

    # 使用直連 opener（略過系統代理，避免 Tailscale 100.x / 區網請求被代理攔截或卡住）
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    for url in urls:
        try:
            req = urllib.request.Request(url, data=body, headers=headers, method="POST")
            with opener.open(req, timeout=2.5) as resp:
                if 200 <= resp.status < 300:
                    host = urllib.parse.urlparse(url).netloc
                    logger.info(f"📡 [遠端通知轉發 -> {host}] {payload.get('title', '')}: {payload.get('message', '')}")
        except Exception as e:
            # 遠端裝置可能休眠或離線，僅記錄 debug 不干擾主流程
            logger.debug(f"遠端通知轉發失敗 ({url}): {e}")

# 忽略本監控腳本自身發出的 macOS 通知（它們已由 show_macos_notification 直接轉發，避免重複）
_SELF_NOTIFICATION_PREFIXES = (
    "LINE QR Code 監控",
    "LINE 監控",
    "LINE 派網紅包",
    "Pionex 登入巡檢",
    "大樹熊限領通知",
    "Felisa:",
    "有可用的軟體更新",
    "Software Update",
    "「LINE 通知」通知",
    "無法將某些資料製作成預期的類型",
)

# 橫幅右側常見時間戳記雜訊
_TIMESTAMP_RE = re.compile(
    r"^(現在|剛剛|now|just now|\d+\s*(秒|分鐘|分|小時|天)前|\d+[smhd]\s*ago|\d{1,2}:\d{2})$",
    re.IGNORECASE,
)


def is_running_in_vm() -> bool:
    """判斷目前是否在 VirtualBuddy / Apple Virtualization VM 內執行"""
    global _IS_VM_CACHED
    if _IS_VM_CACHED is not None:
        return _IS_VM_CACHED
    try:
        model = subprocess.check_output(["sysctl", "-n", "hw.model"], text=True, stderr=subprocess.DEVNULL).strip()
        cpu = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True, stderr=subprocess.DEVNULL).strip()
        _IS_VM_CACHED = ("Virtual" in model) or ("Virtual" in cpu)
    except Exception:
        _IS_VM_CACHED = False
    return _IS_VM_CACHED


def _warn_permission_throttled(err: Exception):
    """將 TCC / 寫入權限錯誤以 WARNING 記錄（每 5 分鐘最多一次，避免洗版）"""
    global _LAST_PERM_WARN_TIME
    now = time.monotonic()
    if now - _LAST_PERM_WARN_TIME >= 300.0 or _LAST_PERM_WARN_TIME == 0.0:
        _LAST_PERM_WARN_TIME = now
        logger.warning(
            f"⚠️ [通知轉發失敗] 無法存取 Mac mini 共享佇列 ({SHARED_HOST_DIR}): {err}\n"
            f"   👉 若為 Operation not permitted，請在 VM「系統設定 → 隱私權與安全性 → 完全取用磁碟（或檔案與資料夾→桌面資料夾）」"
            f"允許 {os.path.realpath(sys.executable)}"
        )


def check_queue_access() -> bool:
    """啟動時檢查共享佇列目錄是否可讀寫"""
    if not is_running_in_vm():
        return False
    try:
        if not os.path.exists(SHARED_HOST_DIR):
            os.makedirs(SHARED_HOST_DIR, exist_ok=True)
        # 測試讀取目錄權限（不寫入實際通知檔，避免誤觸發宿主机通知）
        os.listdir(SHARED_HOST_DIR)
        return True
    except Exception as e:
        _warn_permission_throttled(e)
        return False


def forward_notification_to_host(title: str, message: str, subtitle: str = "", sound: str = "Glass") -> bool:
    """將通知推送到實體 Mac mini 共享佇列，並同步非同步推播至 REMOTE_NOTIFY_URLS（如 MBP）。"""
    payload = {
        "title": title,
        "subtitle": subtitle,
        "message": message,
        "sound": sound,
        "timestamp": time.time(),
    }

    # 若有設定遠端接收端（如透過 Tailscale 連線的 MBP），背景非阻塞推送
    remote_urls = get_remote_notify_urls()
    if remote_urls:
        threading.Thread(
            target=_post_to_remote_hosts,
            args=(payload,),
            daemon=True,
            name="RemoteNotifyPostThread",
        ).start()

    if not is_running_in_vm():
        return bool(remote_urls)

    try:
        if not os.path.exists(SHARED_HOST_DIR):
            os.makedirs(SHARED_HOST_DIR, exist_ok=True)
    except Exception as e:
        _warn_permission_throttled(e)
        return bool(remote_urls)

    # 原子化寫入 (先寫入 .tmp 再 rename)，避免 host 端讀取到未寫完的檔案
    unique_id = f"{int(time.time() * 1000)}_{uuid.uuid4().hex[:6]}"
    tmp_path = os.path.join(SHARED_HOST_DIR, f".tmp_{unique_id}.json")
    final_path = os.path.join(SHARED_HOST_DIR, f"notif_{unique_id}.json")

    try:
        with open(tmp_path, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False)
        os.rename(tmp_path, final_path)
        logger.info(f"📤 [通知轉發 -> Mac mini] {title} {f'({subtitle})' if subtitle else ''}: {message}")
        return True
    except Exception as e:
        _warn_permission_throttled(e)
        try:
            if os.path.exists(tmp_path):
                os.remove(tmp_path)
        except Exception:
            pass
        return bool(remote_urls)


# ────────────────────────────────────────────────────────────
# 右上角通知中心橫幅監聽器（隔離擷取通知中心視窗層）
# ────────────────────────────────────────────────────────────

_banner_watcher_started = False
_last_processed_hashes = {}  # text_hash -> timestamp


def _clean_recent_hashes(ttl=20.0):
    """清理已過期的去重快取"""
    now = time.monotonic()
    expired = [k for k, v in _last_processed_hashes.items() if now - v > ttl]
    for k in expired:
        _last_processed_hashes.pop(k, None)


def _find_notification_center_wid():
    """尋找 macOS 通知中心全螢幕覆蓋層視窗 ID（支援中英文系統）"""
    try:
        ws = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionOnScreenOnly,
            Quartz.kCGNullWindowID,
        )
        for w in (ws or []):
            owner = w.get("kCGWindowOwnerName", "") or ""
            name = w.get("kCGWindowName", "") or ""
            if "通知中心" in owner or "notification" in owner.lower() or "notification center" in name.lower():
                b = w.get("kCGWindowBounds", {})
                if b.get("Width", 0) > 500:
                    return w.get("kCGWindowNumber")
    except Exception:
        pass
    return None


def _find_line_floating_notifs():
    """備援：檢查 LINE 是否有自行繪製的浮動通知小視窗 (排除 layer>=1000 或高<65 的滑鼠懸停 Tooltip)"""
    found = []
    try:
        ws = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionOnScreenOnly,
            Quartz.kCGNullWindowID,
        )
        for w in (ws or []):
            owner = w.get("kCGWindowOwnerName", "") or ""
            layer = w.get("kCGWindowLayer", 0)
            if owner.lower() == "line" and 0 < layer < 100:
                b = w.get("kCGWindowBounds", {})
                bw, bh = b.get("Width", 0), b.get("Height", 0)
                if 220 <= bw <= 520 and 65 <= bh <= 220:
                    found.append(w.get("kCGWindowNumber"))
    except Exception:
        pass
    return found


def _capture_window_bgra(wid, rect=None):
    """擷取指定視窗 ID 的 BGRA 影像（保留 Alpha 通道以精準分離卡片與透明背景）"""
    try:
        capture_rect = rect if rect is not None else Quartz.CGRectNull
        img_ref = Quartz.CGWindowListCreateImage(
            capture_rect,
            Quartz.kCGWindowListOptionIncludingWindow,
            wid,
            Quartz.kCGWindowImageDefault,
        )
        if not img_ref:
            return None
        iw = Quartz.CGImageGetWidth(img_ref)
        ih = Quartz.CGImageGetHeight(img_ref)
        if iw < 10 or ih < 10:
            del img_ref
            return None
        bpr = Quartz.CGImageGetBytesPerRow(img_ref)
        dp = Quartz.CGImageGetDataProvider(img_ref)
        raw = Quartz.CGDataProviderCopyData(dp)
        if not raw:
            del dp, img_ref
            return None
        buf = np.frombuffer(raw, dtype=np.uint8).reshape((ih, bpr))
        bgra = buf[:, :iw * 4].reshape((ih, iw, 4)).copy()
        del buf, raw, dp, img_ref
        return bgra
    except Exception as e:
        logger.debug(f"擷取通知視窗失敗 (wid={wid}): {e}")
        return None


def _segment_banner_cards(bgra):
    """利用 Alpha 通道從通知中心覆蓋層切出每一張獨立橫幅卡片（支援多張堆疊通知）"""
    if bgra is None or bgra.shape[2] < 4:
        return []
    alpha = bgra[:, :, 3]
    if int(np.sum(alpha > 80)) < 1500:
        return []

    mask = (alpha > 80).astype(np.uint8) * 255
    kernel = cv2.getStructuringElement(cv2.MORPH_RECT, (15, 5))
    closed = cv2.morphologyEx(mask, cv2.MORPH_CLOSE, kernel)
    cnts, _ = cv2.findContours(closed, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)

    cards = []
    for c in cnts:
        x, y, w, h = cv2.boundingRect(c)
        if w >= 200 and h >= 55:
            cards.append((y, x, w, h, bgra[y:y + h, x:x + w]))
    cards.sort(key=lambda item: item[0])
    return cards


def _has_line_green_icon(card_bgra) -> bool:
    """檢查橫幅左側圖示區是否含有 LINE 標誌性亮綠色 (#06C755)，支援主圖示與聯絡人頭像右下小綠標"""
    h, w = card_bgra.shape[:2]
    icon_w = min(w, int(h * 1.25))
    icon_bgr = card_bgra[:, :icon_w, :3]
    hsv = cv2.cvtColor(icon_bgr, cv2.COLOR_BGR2HSV)
    # LINE 綠 (#06C755) 在 OpenCV HSV 約 H=72, S=247, V=199
    green_mask = cv2.inRange(hsv, np.array([58, 120, 85]), np.array([86, 255, 255]))
    green_pixels = int(np.sum(green_mask > 0))
    # 即使在 1x 解析度或小角標也有至少 100+ 像素；一般系統通知為 0
    return green_pixels >= 100


def _card_signature(card_bgra):
    """計算卡片低解析度視覺指紋，用於跳過停留在螢幕上未變動的靜態橫幅"""
    small = cv2.resize(card_bgra[:, :, :3], (24, 12), interpolation=cv2.INTER_AREA)
    return small


def _sig_matches_any(sig, prev_sigs) -> bool:
    for ps in prev_sigs:
        if ps.shape == sig.shape:
            diff = np.abs(sig.astype(np.int16) - ps.astype(np.int16))
            if float(np.mean(diff)) < 4.0:
                return True
    return False


def _ocr_card_bgra(card_bgra):
    """將 BGRA 卡片合成白底後以 Apple Vision 提取文字（由上往下排序）"""
    if not _VISION_AVAILABLE or card_bgra is None:
        return []
    try:
        if card_bgra.shape[2] == 4:
            bgr = card_bgra[:, :, :3].astype(np.float32)
            a = card_bgra[:, :, 3:4].astype(np.float32) / 255.0
            comp = (bgr * a + 255.0 * (1.0 - a)).astype(np.uint8)
        else:
            comp = card_bgra

        ok, pbuf = cv2.imencode(".png", comp)
        if not ok:
            return []

        pdata = Foundation.NSData.dataWithBytes_length_(pbuf.tobytes(), len(pbuf))
        req = Vision.VNRecognizeTextRequest.alloc().init()
        # 統一與主程式相同的 Vision OCR 設定，共用單份模型避免多載入記憶體
        req.setRecognitionLanguages_(["zh-Hant", "zh-Hans", "en-US"])
        req.setRecognitionLevel_(0)
        req.setUsesLanguageCorrection_(True)
        try:
            req.setUsesCPUOnly_(True)
        except Exception:
            pass
        hnd = Vision.VNImageRequestHandler.alloc().initWithData_options_(pdata, None)
        if not hnd.performRequests_error_([req], None):
            return []

        items = []
        for r in (req.results() or []):
            cands = r.topCandidates_(1)
            if not cands:
                continue
            txt = cands[0].string().strip()
            if not txt:
                continue
            bb = r.boundingBox()
            # Vision y 軸由下往上，轉成由上往下排序
            y_top = 1.0 - (bb.origin.y + bb.size.height)
            items.append((y_top, bb.origin.x, txt))
        items.sort(key=lambda it: (round(it[0], 2), it[1]))
        del hnd, req, pdata
        return [it[2] for it in items]
    except Exception as e:
        logger.debug(f"橫幅 Vision OCR 例外: {e}")
        return []


def _process_banner_card(card_bgra, force_is_line=False):
    """解析單張橫幅卡片，若為 LINE 通知則轉發至實體 Mac mini"""
    has_green = force_is_line or _has_line_green_icon(card_bgra)
    texts = _ocr_card_bgra(card_bgra)
    if not texts:
        return

    full_joined = " ".join(texts)
    # 排除系統更新與本監控腳本自身的通知
    for prefix in _SELF_NOTIFICATION_PREFIXES:
        if any(t.startswith(prefix) or prefix in t for t in texts):
            return

    is_line_notif = has_green or any("line" in t.lower() for t in texts)
    if not is_line_notif:
        logger.debug(f"略過非 LINE 通知橫幅: {full_joined[:80]}")
        return

    # 過濾純 "LINE" 標籤與時間戳記（如「現在」、「1分鐘前」）
    filtered = [
        t for t in texts
        if t.lower() != "line" and not _TIMESTAMP_RE.match(t)
    ]
    if not filtered:
        return

    title = f"LINE: {filtered[0]}"
    message = " ".join(filtered[1:]) if len(filtered) > 1 else filtered[0]

    notif_hash = f"{title}_{message}"
    now = time.monotonic()
    if notif_hash in _last_processed_hashes:
        return

    _last_processed_hashes[notif_hash] = now
    logger.info(f"🔔 [偵測到 LINE 通知橫幅] {title}: {message}")
    forward_notification_to_host(title=title, message=message, sound="Glass")


def _banner_watcher_loop(check_interval=0.8):
    """監聽右上角通知中心橫幅的背景執行緒（隔離截取通知中心層，零聊天室誤觸）"""
    logger.info("👀 [橫幅監聽] 已啟動右上角 LINE 通知橫幅監聽器（通知中心隔離模式）")

    main_display = Quartz.CGMainDisplayID()
    nc_wid = _find_notification_center_wid()
    prev_card_sigs = []
    loop_count = 0

    while True:
        try:
            time.sleep(check_interval)
            loop_count += 1
            with _autorelease_pool():
                _clean_recent_hashes()

                # 每 30 秒重新驗證一次通知中心視窗 ID（防止 NotificationCenter 重啟後 wid 改變）
                if nc_wid is None or loop_count % 35 == 0:
                    nc_wid = _find_notification_center_wid()

                current_sigs = []

                # 1. 偵測 macOS 通知中心右側堆疊橫幅（高度 460pt 可容納 3~4 則堆疊通知）
                if nc_wid is not None:
                    screen_w = Quartz.CGDisplayPixelsWide(main_display)
                    if screen_w > 420:
                        rect = Quartz.CGRectMake(screen_w - 410, 20, 410, 460)
                        bgra = _capture_window_bgra(nc_wid, rect=rect)
                        cards = _segment_banner_cards(bgra)
                        del bgra
                        for _, _, _, _, card in cards:
                            sig = _card_signature(card)
                            current_sigs.append(sig)
                            if not _sig_matches_any(sig, prev_card_sigs):
                                _process_banner_card(card, force_is_line=False)

                # 2. 備援：偵測 LINE 自行繪製的浮動通知小視窗
                for lwid in _find_line_floating_notifs():
                    lbgra = _capture_window_bgra(lwid)
                    if lbgra is not None:
                        sig = _card_signature(lbgra)
                        current_sigs.append(sig)
                        if not _sig_matches_any(sig, prev_card_sigs):
                            _process_banner_card(lbgra, force_is_line=True)
                        del lbgra

                prev_card_sigs = current_sigs

            if loop_count % 200 == 0:
                gc.collect()

        except Exception as e:
            logger.debug(f"橫幅監聽例外: {e}")
            time.sleep(1.0)


def start_banner_watcher():
    """啟動右上角橫幅監聽器（若非在 VM 則直接靜默返回）"""
    global _banner_watcher_started
    if _banner_watcher_started:
        return
    if not is_running_in_vm():
        logger.info("ℹ️ 實體機環境偵測：非 VM 執行，已自動停用通知轉發與橫幅監聽器。")
        return

    # 啟動時先檢查一次共享佇列存取權限，若被 TCC 擋住立刻在日誌顯示提醒
    if check_queue_access():
        logger.info(f"✅ [通知轉發] 共享佇列目錄存取正常: {SHARED_HOST_DIR}")

    remote_urls = get_remote_notify_urls()
    if remote_urls:
        logger.info(f"📡 [遠端通知轉發] 已啟用 HTTP 推送目標: {', '.join(remote_urls)}")

    _banner_watcher_started = True
    t = threading.Thread(target=_banner_watcher_loop, daemon=True, name="BannerWatcherThread")
    t.start()

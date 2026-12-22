#!/usr/bin/env python3
"""Mocked unit tests for VM CPU, replayd, System Events, and disk-write optimizations."""

import datetime
import importlib.machinery
import importlib.util
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

import cv2
import numpy as np

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)


def _load_monitor_module():
    script_path = os.path.join(REPO_ROOT, "AutoLINE_scan_qrcode.command")
    loader = importlib.machinery.SourceFileLoader("autoline_monitor_test", script_path)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    old_argv = sys.argv
    try:
        sys.argv = [script_path, "--no-reset-cooldown"]
        loader.exec_module(mod)
    finally:
        sys.argv = old_argv
    return mod


def _make_fake_cgimage(arr_bgra):
    return {
        "arr": arr_bgra,
        "height": arr_bgra.shape[0],
        "width": arr_bgra.shape[1],
        "bpr": arr_bgra.shape[1] * 4,
    }


class TestAutoLinePerfOptimizations(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_monitor_module()
        import vm_notification_forwarder as vmf

        cls.vmf = vmf

    def setUp(self):
        self.mod._window_frame_sigs.clear()
        with self.mod._window_list_cache_lock:
            self.mod._window_list_cache = None
            self.mod._window_list_cache_ts = 0.0
        self.mod._claiming_in_progress = False
        self.mod._last_claim_start_time = 0.0
        self.vmf._recent_forwarded_notifs.clear()
        self.vmf._last_processed_hashes.clear()
        self.vmf._queue_slot_index = 0
        self.vmf._queue_dir_verified = False

    def test_get_system_idle_time_uses_quartz_no_subprocess(self):
        with mock.patch.object(
            self.mod.Quartz, "CGEventSourceSecondsSinceLastEventType", return_value=42.5
        ) as mock_q, mock.patch.object(self.mod.subprocess, "run") as mock_run:
            idle = self.mod.get_system_idle_time()
        self.assertEqual(idle, 42.5)
        mock_q.assert_called_once()
        mock_run.assert_not_called()

    def test_activate_line_nudges_mouse_without_stealing_focus_when_frontmost(self):
        fake_pos = types.SimpleNamespace(x=100.0, y=200.0)
        with mock.patch.object(
            self.mod, "_get_frontmost_app_info", return_value=("LINE", "jp.naver.line.mac")
        ), mock.patch.object(self.mod, "_activate_line_native") as mock_act, mock.patch.object(
            self.mod.Quartz, "CGEventCreate", return_value=object()
        ), mock.patch.object(
            self.mod.Quartz, "CGEventGetLocation", return_value=fake_pos
        ), mock.patch.object(
            self.mod.Quartz, "CGEventCreateMouseEvent", return_value=object()
        ), mock.patch.object(
            self.mod.Quartz, "CGEventPost"
        ) as mock_post, mock.patch.object(
            self.mod.time, "sleep"
        ), mock.patch.object(
            self.mod.subprocess, "run"
        ) as mock_run:
            ok = self.mod.activate_line_for_refresh()
        self.assertTrue(ok)
        mock_act.assert_not_called()
        self.assertEqual(mock_post.call_count, 2)
        mock_run.assert_not_called()

    def test_activate_line_uses_appkit_when_background(self):
        fake_pos = types.SimpleNamespace(x=100.0, y=200.0)
        with mock.patch.object(
            self.mod, "_get_frontmost_app_info", return_value=("Safari", "com.apple.Safari")
        ), mock.patch.object(
            self.mod, "_activate_line_native", return_value=True
        ) as mock_act, mock.patch.object(
            self.mod.Quartz, "CGEventCreate", return_value=object()
        ), mock.patch.object(
            self.mod.Quartz, "CGEventGetLocation", return_value=fake_pos
        ), mock.patch.object(
            self.mod.Quartz, "CGEventCreateMouseEvent", return_value=object()
        ), mock.patch.object(
            self.mod.Quartz, "CGEventPost"
        ) as mock_post, mock.patch.object(
            self.mod.time, "sleep"
        ), mock.patch.object(
            self.mod.subprocess, "run"
        ) as mock_run:
            ok = self.mod.activate_line_for_refresh()
        self.assertTrue(ok)
        mock_act.assert_called_once()
        self.assertEqual(mock_post.call_count, 2)
        mock_run.assert_not_called()

    def test_dismiss_system_dialogs_skips_osascript_when_no_dialog(self):
        fake_windows = [
            {
                "kCGWindowOwnerName": "LINE",
                "kCGWindowLayer": 0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 900, "Height": 800},
            },
            {
                "kCGWindowOwnerName": "Safari",
                "kCGWindowLayer": 0,
                "kCGWindowBounds": {"X": 100, "Y": 50, "Width": 1200, "Height": 800},
            },
            {
                "kCGWindowOwnerName": "NotificationCenter",
                "kCGWindowLayer": 23,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 2240, "Height": 1360},
            },
            {
                "kCGWindowOwnerName": "通知中心",
                "kCGWindowLayer": 23,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 1314, "Height": 985},
            },
        ]
        self.assertEqual(self.mod._detect_dialog_owner_processes(fake_windows), [])
        with mock.patch.object(
            self.mod, "get_cached_onscreen_windows", return_value=fake_windows
        ), mock.patch.object(self.mod.subprocess, "run") as mock_run:
            self.mod.dismiss_system_dialogs()
        mock_run.assert_not_called()

    def test_dismiss_system_dialogs_triggers_only_on_real_dialog(self):
        fake_windows = [
            {
                "kCGWindowOwnerName": "通知中心",
                "kCGWindowLayer": 23,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 1314, "Height": 985},
            },
            {
                "kCGWindowOwnerName": "CoreServicesUIAgent",
                "kCGWindowLayer": 0,
                "kCGWindowBounds": {"X": 500, "Y": 300, "Width": 420, "Height": 240},
            },
        ]
        self.assertEqual(
            self.mod._detect_dialog_owner_processes(fake_windows), ["CoreServicesUIAgent"]
        )
        fake_res = types.SimpleNamespace(stdout="")
        with mock.patch.object(
            self.mod, "get_cached_onscreen_windows", return_value=fake_windows
        ), mock.patch.object(
            self.mod.subprocess, "run", return_value=fake_res
        ) as mock_run:
            self.mod.dismiss_system_dialogs()
        mock_run.assert_called_once()
        cmd = mock_run.call_args[0][0]
        self.assertEqual(cmd[0], "osascript")
        self.assertIn('"CoreServicesUIAgent"', cmd[2])
        self.assertNotIn('"NotificationCenter"', cmd[2])
        self.assertNotIn('"UserNotificationCenter"', cmd[2])

    def test_dismiss_dialog_applescript_never_clicks_dont_allow(self):
        script = self.mod._build_dismiss_dialog_applescript(["CoreServicesUIAgent"])
        neg_match = re.search(r"set isNegative to \((.+)\)", script)
        pos_match = re.search(r"set isPositive to \((.+)\)", script)
        self.assertIsNotNone(neg_match)
        self.assertIsNotNone(pos_match)
        neg_expr = neg_match.group(1)
        pos_expr = pos_match.group(1)

        def eval_button(label):
            escaped = label.replace("\\", "\\\\").replace('"', '\\"')
            eval_script = (
                f'set bName to "{escaped}"\n'
                f"set isNegative to ({neg_expr})\n"
                f"set isPositive to ({pos_expr})\n"
                "if (not isNegative) and isPositive then\n"
                '    return "CLICK"\n'
                "else\n"
                '    return "SKIP"\n'
                "end if"
            )
            res = subprocess.run(
                ["osascript", "-e", eval_script],
                capture_output=True,
                text=True,
                timeout=5,
                check=True,
            )
            return res.stdout.strip()

        must_skip = [
            "不允許",
            "不允许",
            "Don't Allow",
            "Don’t Allow",
            "Do Not Allow",
            "Disallow",
            "Deny",
            "取消",
            "稍後決定",
            "不保留",
            "不好",
        ]
        must_click = [
            "允許",
            "繼續允許",
            "允許一個月",
            "Allow",
            "Continue to Allow",
            "Keep Allowing",
            "好",
            "OK",
            "保留",
            "關閉",
            "Close",
        ]
        for label in must_skip:
            with self.subTest(skip=label):
                self.assertEqual(eval_button(label), "SKIP")
        for label in must_click:
            with self.subTest(click=label):
                self.assertEqual(eval_button(label), "CLICK")

    def test_extend_screencapture_approval_skips_when_already_2099(self):
        future_dt = datetime.datetime(2099, 1, 1, 0, 0, 0)
        py_bin = sys.executable
        targets = list(
            dict.fromkeys(
                [
                    py_bin,
                    os.path.realpath(py_bin),
                    py_bin.replace(".11", "") if ".11" in py_bin else py_bin + ".11",
                    "/opt/homebrew/opt/python@3.11/bin/python3.11",
                    "/opt/homebrew/bin/python3.11",
                    "python.exe",
                    "org.python.python",
                ]
            )
        )
        good_entry = {
            "kScreenCaptureAlertableUsageCount": 0,
            "kScreenCaptureApprovalLastAlerted": future_dt,
            "kScreenCaptureApprovalLastUsed": future_dt,
            "kScreenCapturePrivacyHintDate": future_dt,
            "kScreenCapturePrivacyHintPolicy": 7776000,
        }
        with tempfile.TemporaryDirectory() as td:
            plist_path = os.path.join(td, "ScreenCaptureApprovals.plist")
            with open(plist_path, "wb") as f:
                plistlib.dump({t: dict(good_entry) for t in targets}, f)
            with mock.patch.object(self.mod.subprocess, "run") as mock_run:
                updated = self.mod.extend_screencapture_approval(plist_path)
            self.assertFalse(updated)
            mock_run.assert_not_called()

            # Mutate one entry to stale year and verify only that entry triggers defaults write
            stale = {t: dict(good_entry) for t in targets}
            stale[targets[0]]["kScreenCaptureApprovalLastAlerted"] = datetime.datetime(2025, 1, 1)
            with open(plist_path, "wb") as f:
                plistlib.dump(stale, f)
            with mock.patch.object(self.mod.subprocess, "run") as mock_run:
                updated = self.mod.extend_screencapture_approval(plist_path)
            self.assertTrue(updated)
            self.assertEqual(mock_run.call_count, 1)
            self.assertEqual(mock_run.call_args[0][0][3], targets[0])

    def test_window_roi_probe_batch_and_frame_unchanged(self):
        bounds = {"X": 100, "Y": 50, "Width": 500, "Height": 1000}
        roi = self.mod._build_window_roi_rect(bounds, is_browser=False)
        self.assertIsNotNone(roi)
        self.assertAlmostEqual(roi.origin.x, 100.0)
        self.assertAlmostEqual(roi.origin.y, 110.0)  # 50 + 1000*0.06
        self.assertAlmostEqual(roi.size.width, 500.0)
        self.assertAlmostEqual(roi.size.height, 800.0)  # 1000*(1-0.06-0.14)

        bro_roi = self.mod._build_window_roi_rect(bounds, is_browser=True)
        self.assertAlmostEqual(bro_roi.origin.y, 130.0)  # 50 + 1000*0.08
        self.assertAlmostEqual(bro_roi.size.height, 920.0)

        # Occlusion ignores transparent & layer-23 overlay windows
        ws = [
            {
                "kCGWindowOwnerName": "通知中心",
                "kCGWindowLayer": 23,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 2000, "Height": 1200},
            },
            {
                "kCGWindowOwnerName": "LINE",
                "kCGWindowLayer": 0,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 500, "Height": 800},
            },
            {
                "kCGWindowOwnerName": "LINE",
                "kCGWindowLayer": 0,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 510, "Y": 0, "Width": 500, "Height": 800},
            },
            {
                "kCGWindowOwnerName": "Safari",
                "kCGWindowLayer": 0,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 200, "Y": 0, "Width": 500, "Height": 800},
            },
        ]
        self.assertFalse(self.mod._is_window_occluded(1, ws[1]["kCGWindowBounds"], ws))
        self.assertFalse(self.mod._is_window_occluded(2, ws[2]["kCGWindowBounds"], ws))
        self.assertTrue(self.mod._is_window_occluded(3, ws[3]["kCGWindowBounds"], ws))

        # Batch capture merges two adjacent unoccluded windows into ONE CGWindowListCreateImage call
        fake_bgra = np.zeros((640, 1010, 4), dtype=np.uint8)
        fake_bgra[:, :500, 0] = 10
        fake_bgra[:, 510:, 0] = 200
        fake_img = _make_fake_cgimage(fake_bgra)
        win_infos = [
            {"window_id": 11, "bounds": ws[1]["kCGWindowBounds"], "is_browser": False, "occluded": False},
            {"window_id": 12, "bounds": ws[2]["kCGWindowBounds"], "is_browser": False, "occluded": False},
        ]
        with mock.patch.object(
            self.mod.Quartz, "CGWindowListCreateImage", return_value=fake_img
        ) as mock_cap, mock.patch.object(
            self.mod.Quartz, "CGImageGetWidth", side_effect=lambda ref: ref["width"]
        ), mock.patch.object(
            self.mod.Quartz, "CGImageGetHeight", side_effect=lambda ref: ref["height"]
        ), mock.patch.object(
            self.mod.Quartz, "CGImageGetBytesPerRow", side_effect=lambda ref: ref["bpr"]
        ), mock.patch.object(
            self.mod.Quartz, "CGImageGetDataProvider", side_effect=lambda ref: ref["arr"]
        ), mock.patch.object(
            self.mod.Quartz, "CGDataProviderCopyData", side_effect=lambda dp: dp.tobytes()
        ):
            batch = self.mod._capture_unoccluded_probe_batch(win_infos)
        mock_cap.assert_called_once()
        self.assertEqual(mock_cap.call_args[0][3], self.mod.Quartz.kCGWindowImageNominalResolution)
        self.assertIn(11, batch)
        self.assertIn(12, batch)
        self.assertEqual(int(batch[11][0][0, 0, 0]), 10)
        self.assertEqual(int(batch[12][0][0, 0, 0]), 200)

        # ROI _frame_unchanged uses frame directly and detects change
        f1 = np.full((200, 200, 3), 120, dtype=np.uint8)
        f2 = f1.copy()
        f3 = f1.copy()
        f3[:100, :100] = 250
        self.assertFalse(self.mod._frame_unchanged(99, f1, is_roi=True))
        self.assertTrue(self.mod._frame_unchanged(99, f2, is_roi=True))
        self.assertFalse(self.mod._frame_unchanged(99, f3, is_roi=True))

        # Prune removes closed window signatures
        self.mod._window_frame_sigs[100] = f1
        self.mod._prune_window_frame_sigs([99])
        self.assertIn(99, self.mod._window_frame_sigs)
        self.assertNotIn(100, self.mod._window_frame_sigs)

        # _capture_window_probe falls back to full nominal if ROI fails
        with mock.patch.object(
            self.mod, "_capture_window_by_id", side_effect=[None, f1]
        ) as mock_by_id:
            img, is_roi = self.mod._capture_window_probe(77, bounds, is_browser=False)
        self.assertIs(img, f1)
        self.assertFalse(is_roi)
        self.assertEqual(mock_by_id.call_count, 2)
        self.assertTrue(mock_by_id.call_args_list[0].kwargs["nominal_resolution"])
        self.assertTrue(mock_by_id.call_args_list[1].kwargs["nominal_resolution"])

    def test_detect_qrcodes_fast_mode_and_bounded_preprocess(self):
        frame = np.full((2400, 1800, 3), 255, dtype=np.uint8)
        # fast_mode skips pyzbar and preprocess completely
        with mock.patch.object(self.mod, "_read_barcodes_safe", return_value=[]), mock.patch.object(
            self.mod, "decode"
        ) as mock_pyzbar, mock.patch.object(self.mod.cv2, "adaptiveThreshold") as mock_adapt:
            res = self.mod.detect_qrcodes(frame, fast_mode=True)
        self.assertEqual(res, set())
        mock_pyzbar.assert_not_called()
        mock_adapt.assert_not_called()

        # preprocess_image caps size at existing dimensions for >=2200px 2x Retina frames
        processed = self.mod.preprocess_image(frame)
        self.assertEqual(processed[1].shape, (2400, 1800))

        # smaller frame (<1600px) still gets 2x upscale
        small = np.full((400, 600, 3), 255, dtype=np.uint8)
        processed_small = self.mod.preprocess_image(small)
        self.assertEqual(processed_small[1].shape, (800, 1200))

    def test_extract_pionex_cards_downscaled_detection(self):
        canvas = np.full((1600, 1800, 3), 255, dtype=np.uint8)
        # Bright orange card in BGR matching HSV [7..25, 130..255, 150..255]
        canvas[300:700, 200:500] = (0, 140, 255)

        fake_obs = mock.MagicMock()
        fake_cand = mock.MagicMock()
        fake_cand.string.return_value = "紅包密語 AB12CD34"
        fake_obs.topCandidates_.return_value = [fake_cand]

        fake_req = mock.MagicMock()
        fake_req.results.return_value = [fake_obs]

        fake_hnd = mock.MagicMock()
        fake_hnd.performRequests_error_.return_value = True

        fake_foundation = types.SimpleNamespace(
            NSData=mock.MagicMock(dataWithBytes_length_=mock.MagicMock(return_value=b"x"))
        )
        fake_vision = types.SimpleNamespace(
            VNRecognizeTextRequest=mock.MagicMock(alloc=lambda: mock.MagicMock(init=lambda: fake_req)),
            VNImageRequestHandler=mock.MagicMock(
                alloc=lambda: mock.MagicMock(initWithData_options_=lambda d, o: fake_hnd)
            ),
        )

        with mock.patch.dict(sys.modules, {"Foundation": fake_foundation, "Vision": fake_vision}), mock.patch.object(
            self.mod, "_VISION_AVAILABLE", True
        ), mock.patch.object(
            self.mod, "is_dashuxiong_sender", return_value=(False, 0.0, "")
        ), mock.patch.object(
            self.mod, "_encode_for_vision", wraps=self.mod._encode_for_vision
        ) as mock_enc:
            tokens = self.mod.extract_pionex_cards_in_frame(canvas)
        self.assertIn("AB12CD34", tokens)
        # Verify Vision received full-res card crop (~300x400), not downscaled (~150x200)
        full_card_shapes = [call.args[0].shape[:2] for call in mock_enc.call_args_list]
        self.assertTrue(any(h >= 380 and w >= 280 for h, w in full_card_shapes), full_card_shapes)

    def test_cleanup_old_pionex_tabs_protects_sign_and_latest(self):
        script = self.mod._build_cleanup_pionex_tabs_script(keep_token="ABC12345;bad", max_keep=1)
        self.assertIn('set keepToken to "ABC12345bad"', script)
        self.assertIn('"/sign"', script)
        self.assertIn('"/login"', script)
        self.assertIn('"/register"', script)
        self.assertIn("set maxKeep to 1", script)

        with mock.patch.object(self.mod.subprocess, "run") as mock_run:
            self.assertEqual(self.mod.cleanup_old_pionex_tabs("ABC12345", max_keep=0), 0)
            mock_run.assert_not_called()

        with mock.patch.object(self.mod, "_is_app_running", return_value=False), mock.patch.object(
            self.mod.subprocess, "run"
        ) as mock_run:
            self.assertEqual(self.mod.cleanup_old_pionex_tabs("ABC12345", max_keep=1), 0)
            mock_run.assert_not_called()

        fake_res = types.SimpleNamespace(stdout="2\n")
        with mock.patch.object(self.mod, "_is_app_running", return_value=True), mock.patch.object(
            self.mod.subprocess, "run", return_value=fake_res
        ) as mock_run:
            self.assertEqual(self.mod.cleanup_old_pionex_tabs("ABC12345", max_keep=1), 2)
            mock_run.assert_called_once()

    def test_truncate_large_log_trims_oversized_file(self):
        with tempfile.TemporaryDirectory() as td:
            log_path = os.path.join(td, "launchd_stdout.log")
            with open(log_path, "wb") as f:
                f.write(b"A" * 5000 + b"TAIL_MARKER")
            self.assertFalse(self.mod._truncate_large_log(log_path, max_bytes=10000, keep_tail_bytes=200))
            self.assertTrue(self.mod._truncate_large_log(log_path, max_bytes=1000, keep_tail_bytes=200))
            with open(log_path, "rb") as f:
                content = f.read()
            self.assertEqual(len(content), 200)
            self.assertTrue(content.endswith(b"TAIL_MARKER"))

    def test_vm_notification_forwarder_queue_ring_slots_dedup_and_cleanup(self):
        with tempfile.TemporaryDirectory() as td:
            stale_tmp = os.path.join(td, ".tmp_old_123.json")
            fresh_tmp = os.path.join(td, ".tmp_fresh_456.json")
            with open(stale_tmp, "w", encoding="utf-8") as f:
                f.write("{}")
            with open(fresh_tmp, "w", encoding="utf-8") as f:
                f.write("{}")
            old_ts = os.path.getmtime(stale_tmp) - 120
            os.utime(stale_tmp, (old_ts, old_ts))

            with mock.patch.object(self.vmf, "SHARED_HOST_DIR", td), mock.patch.object(
                self.vmf, "is_running_in_vm", return_value=True
            ), mock.patch.object(self.vmf, "get_remote_notify_urls", return_value=[]):
                self.assertTrue(self.vmf.check_queue_access())
                self.assertFalse(os.path.exists(stale_tmp))
                self.assertTrue(os.path.exists(fresh_tmp))

                # First write uses rotating slot notif_00.json with clean open/close
                open_calls = []
                close_calls = []
                real_open = os.open
                real_close = os.close

                def tracked_open(*args, **kwargs):
                    fd = real_open(*args, **kwargs)
                    open_calls.append(fd)
                    return fd

                def tracked_close(fd):
                    close_calls.append(fd)
                    return real_close(fd)

                with mock.patch.object(self.vmf.os, "open", side_effect=tracked_open), mock.patch.object(
                    self.vmf.os, "close", side_effect=tracked_close
                ):
                    self.assertTrue(self.vmf.forward_notification_to_host("LINE: A", "msg1"))
                    # Duplicate within TTL is skipped
                    self.assertFalse(self.vmf.forward_notification_to_host("LINE: A", "msg1"))
                    # Distinct message rotates to notif_01.json
                    self.assertTrue(self.vmf.forward_notification_to_host("LINE: B", "msg2"))

                self.assertEqual(len(open_calls), len(close_calls))
                self.assertTrue(os.path.exists(os.path.join(td, "notif_00.json")))
                self.assertTrue(os.path.exists(os.path.join(td, "notif_01.json")))
                self.assertFalse(os.path.exists(os.path.join(td, ".tmp_write.json")))
                with open(os.path.join(td, "notif_00.json"), encoding="utf-8") as f:
                    payload = json.load(f)
                self.assertEqual(payload["title"], "LINE: A")
                self.assertEqual(payload["message"], "msg1")

                # When all 16 slots are occupied, falls back to unique filename without overwriting
                for i in range(self.vmf._QUEUE_RING_SLOTS):
                    with open(os.path.join(td, f"notif_{i:02d}.json"), "w", encoding="utf-8") as f:
                        f.write('{"occupied": true}')
                self.assertTrue(self.vmf.forward_notification_to_host("LINE: C", "msg3"))
                json_files = [n for n in os.listdir(td) if n.startswith("notif_") and n.endswith(".json")]
                self.assertEqual(len(json_files), 17)

    def test_vm_notification_forwarder_banner_two_stage_probe_and_shared_windows(self):
        # 1. Empty 1x probe -> skips full-res capture & OCR
        empty_bgra = np.zeros((460, 410, 4), dtype=np.uint8)
        with mock.patch.object(
            self.vmf, "_capture_window_bgra", return_value=empty_bgra
        ) as mock_cap, mock.patch.object(self.vmf, "_process_banner_card") as mock_proc:
            sigs = self.vmf._scan_notification_center_once(23, 1440, [])
        self.assertEqual(sigs, [])
        self.assertEqual(mock_cap.call_count, 1)
        self.assertTrue(mock_cap.call_args.kwargs["nominal_resolution"])
        mock_proc.assert_not_called()

        # 2. New banner on 1x probe -> triggers 2x full-res capture + OCR once
        probe_banner = np.zeros((460, 410, 4), dtype=np.uint8)
        probe_banner[20:100, 20:300, :3] = 220
        probe_banner[20:100, 20:300, 3] = 255
        full_banner = np.zeros((920, 820, 4), dtype=np.uint8)
        full_banner[40:200, 40:600, :3] = 220
        full_banner[40:200, 40:600, 3] = 255

        with mock.patch.object(
            self.vmf, "_capture_window_bgra", side_effect=[probe_banner, full_banner]
        ) as mock_cap, mock.patch.object(self.vmf, "_process_banner_card") as mock_proc:
            sigs = self.vmf._scan_notification_center_once(23, 1440, [])
        self.assertEqual(len(sigs), 1)
        self.assertEqual(mock_cap.call_count, 2)
        self.assertTrue(mock_cap.call_args_list[0].kwargs["nominal_resolution"])
        self.assertFalse(mock_cap.call_args_list[1].kwargs["nominal_resolution"])
        mock_proc.assert_called_once()

        # 3. Same banner still onscreen -> skips full-res capture & OCR
        with mock.patch.object(
            self.vmf, "_capture_window_bgra", return_value=probe_banner
        ) as mock_cap, mock.patch.object(self.vmf, "_process_banner_card") as mock_proc:
            sigs2 = self.vmf._scan_notification_center_once(23, 1440, sigs)
        self.assertEqual(len(sigs2), 1)
        self.assertEqual(mock_cap.call_count, 1)
        mock_proc.assert_not_called()

        # 4. Shared window_list avoids Quartz CGWindowListCopyWindowInfo calls
        shared_ws = [
            {
                "kCGWindowOwnerName": "通知中心",
                "kCGWindowName": "Notification Center",
                "kCGWindowNumber": 23,
                "kCGWindowBounds": {"Width": 1314, "Height": 985},
            },
            {
                "kCGWindowOwnerName": "LINE",
                "kCGWindowLayer": 2,
                "kCGWindowNumber": 55,
                "kCGWindowBounds": {"Width": 320, "Height": 100},
            },
        ]
        with mock.patch.object(self.vmf.Quartz, "CGWindowListCopyWindowInfo") as mock_cw:
            self.assertEqual(self.vmf._find_notification_center_wid(window_list=shared_ws), 23)
            self.assertEqual(self.vmf._find_line_floating_notifs(window_list=shared_ws), [55])
        mock_cw.assert_not_called()

    def test_display_sleep_assertion_acquire_and_release(self):
        # Ensure clean initial state
        self.mod._release_display_sleep_assertion()
        mode, val = self.mod._acquire_display_sleep_assertion("AutoLINE unit test assertion")
        try:
            self.assertEqual(mode, "iokit")
            self.assertIsInstance(val, int)
            self.assertGreater(val, 0)
            # Idempotent re-acquire returns the same assertion id
            mode2, val2 = self.mod._acquire_display_sleep_assertion("AutoLINE unit test assertion")
            self.assertEqual((mode2, val2), (mode, val))
        finally:
            released = self.mod._release_display_sleep_assertion()
        self.assertTrue(released)
        self.assertIsNone(self.mod._display_sleep_assertion_id)

        # Fallback to caffeinate -d -w <pid> when IOKit ctypes fails
        fake_proc = mock.MagicMock()
        fake_proc.pid = 54321
        fake_proc.poll.return_value = None
        with mock.patch("ctypes.CDLL", side_effect=OSError("no IOKit")), mock.patch.object(
            self.mod.subprocess, "Popen", return_value=fake_proc
        ) as mock_popen:
            fb_mode, fb_val = self.mod._acquire_display_sleep_assertion("fallback test")
            self.assertEqual((fb_mode, fb_val), ("caffeinate", 54321))
            mock_popen.assert_called_once()
            self.assertEqual(mock_popen.call_args[0][0][:3], ["caffeinate", "-d", "-w"])
            self.assertTrue(self.mod._release_display_sleep_assertion())
            fake_proc.terminate.assert_called_once()

    def test_is_window_occluded_detects_lock_shield_windows(self):
        ws = [
            {
                "kCGWindowOwnerName": "Window Server",
                "kCGWindowLayer": 2147483630,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 1536, "Height": 895},
            },
            {
                "kCGWindowOwnerName": "loginwindow",
                "kCGWindowLayer": 2001,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 1536, "Height": 895},
            },
            {
                "kCGWindowOwnerName": "LINE",
                "kCGWindowLayer": 0,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 1132, "Y": 30, "Width": 403, "Height": 806},
            },
        ]
        # Shield window at layer 2001 must mark LINE occluded
        self.assertTrue(self.mod._is_window_occluded(2, ws[2]["kCGWindowBounds"], ws))
        # ScreenSaverEngine shield at layer 2000 also occludes
        ws_ss = [
            {
                "kCGWindowOwnerName": "ScreenSaverEngine",
                "kCGWindowLayer": 2000,
                "kCGWindowAlpha": 1.0,
                "kCGWindowBounds": {"X": 0, "Y": 0, "Width": 1536, "Height": 895},
            },
            ws[2],
        ]
        self.assertTrue(self.mod._is_window_occluded(1, ws_ss[1]["kCGWindowBounds"], ws_ss))
        # Normal Window Server high-layer indicator alone does NOT occlude
        ws_normal = [ws[0], ws[2]]
        self.assertFalse(self.mod._is_window_occluded(1, ws_normal[1]["kCGWindowBounds"], ws_normal))

    def test_felisa_base_x_not_hijacked_by_short_bubbles(self):
        # Exact reproduction of 2026-12-22 12:34 wid=94 (fw=806, fh=1612):
        # 4 sender headers at x=112..114 vs 5 short chat bubbles at x=140
        fw, fh = 806, 1612
        ocr_items = [
            {"text": "GG先生", "x": 112, "y": 325, "w": 80, "h": 24, "rel_x": 112 / fw, "rel_y": 325 / fh},
            {"text": "我颱風天考試怎麼過的都不知道", "x": 140, "y": 381, "w": 360, "h": 28, "rel_x": 140 / fw, "rel_y": 381 / fh},
            {"text": "GG先生", "x": 112, "y": 473, "w": 80, "h": 24, "rel_x": 112 / fw, "rel_y": 473 / fh},
            {"text": "考官如果在那邊叫你快就把他當石", "x": 140, "y": 529, "w": 391, "h": 30, "rel_x": 140 / fw, "rel_y": 529 / fh},
            {"text": "頭", "x": 140, "y": 567, "w": 28, "h": 28, "rel_x": 140 / fw, "rel_y": 567 / fh},
            {"text": "QQi-Z", "x": 112, "y": 658, "w": 72, "h": 24, "rel_x": 112 / fw, "rel_y": 658 / fh},
            {"text": "石頭人", "x": 140, "y": 714, "w": 80, "h": 28, "rel_x": 140 / fw, "rel_y": 714 / fh},
            {"text": "Felisa", "x": 112, "y": 805, "w": 65, "h": 23, "rel_x": 112 / fw, "rel_y": 805 / fh},
            {"text": "蛤我的考官超嚴格的嗚嗚嗚", "x": 140, "y": 861, "w": 313, "h": 28, "rel_x": 140 / fw, "rel_y": 861 / fh},
            {"text": "GG先生", "x": 114, "y": 953, "w": 80, "h": 24, "rel_x": 114 / fw, "rel_y": 953 / fh},
        ]
        self.assertEqual(self.mod._estimate_sender_base_x(ocr_items, fw), 112)

        # Wide window (fw=1200) where bubbles (x=156, rx=0.13) also fall below 0.16*fw:
        # leftmost multi-item cluster (x=120) must still win over bubble cluster (x=156)
        wide_items = [
            {"text": "Felisa", "x": 120, "y": 200, "w": 60, "h": 24, "rel_x": 0.10, "rel_y": 0.20},
            {"text": "短句一", "x": 156, "y": 240, "w": 80, "h": 24, "rel_x": 0.13, "rel_y": 0.24},
            {"text": "短句二", "x": 156, "y": 280, "w": 80, "h": 24, "rel_x": 0.13, "rel_y": 0.28},
            {"text": "短句三", "x": 156, "y": 320, "w": 80, "h": 24, "rel_x": 0.13, "rel_y": 0.32},
            {"text": "GG先生", "x": 120, "y": 400, "w": 70, "h": 24, "rel_x": 0.10, "rel_y": 0.40},
            {"text": "短句四", "x": 156, "y": 440, "w": 80, "h": 24, "rel_x": 0.13, "rel_y": 0.44},
        ]
        self.assertEqual(self.mod._estimate_sender_base_x(wide_items, 1200), 120)

        # End-to-end check_and_forward_felisa_messages detects and forwards Felisa's 12:34 message
        blank_frame = np.full((fh, fw, 3), 240, dtype=np.uint8)
        with mock.patch.object(self.mod, "_VISION_AVAILABLE", True), mock.patch.object(
            self.mod, "is_felisa_message_duplicate", return_value=False
        ), mock.patch.object(self.mod, "show_macos_notification") as mock_notif, mock.patch.object(
            self.mod, "send_felisa_telegram_notification"
        ) as mock_tg, mock.patch.object(
            self.mod, "record_felisa_message_processed"
        ) as mock_rec:
            self.mod.check_and_forward_felisa_messages(blank_frame, ocr_items=ocr_items)
        mock_tg.assert_called_once_with("Felisa: 蛤我的考官超嚴格的嗚嗚嗚")
        mock_rec.assert_called_once_with("蛤我的考官超嚴格的嗚嗚嗚")
        mock_notif.assert_called_once()


if __name__ == "__main__":
    unittest.main()

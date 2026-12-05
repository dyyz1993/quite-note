"""check_host_idle 的单元测试：判「测试机有人在用」的纯函数 + 用假窗口列表喂过滤逻辑。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_check_host_idle.py' -v
"""
import importlib.util
import io
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("check_host_idle", ROOT / "check_host_idle.py")
idle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(idle)


def window(owner="微信", width=800, height=600, layer=0, alpha=1.0):
    # 默认参数：普通应用窗口在层 0；系统弹窗（授权框）在层 8
    return {"kCGWindowOwnerName": owner, "kCGWindowBounds": {"Width": width, "Height": height},
            "kCGWindowLayer": layer, "kCGWindowAlpha": alpha}


class DecideTests(unittest.TestCase):
    def test_no_recent_input_and_no_foreign_window_is_free(self):
        free, reasons = idle.decide(idle=300, front="Finder", foreign={})
        self.assertTrue(free)
        self.assertEqual(reasons, [])

    def test_recent_input_blocks(self):
        free, reasons = idle.decide(idle=30, front="Finder", foreign={}, is_desktop=True)
        self.assertFalse(free)
        self.assertEqual(reasons, ["30 秒前还有键鼠输入"])

    def test_front_app_alone_does_not_block_but_is_reported_with_recent_input(self):
        # 人离开后前台停在别的应用是常态，不能只凭前台就拦
        self.assertTrue(idle.decide(idle=300, front="微信", foreign={})[0])
        free, reasons = idle.decide(idle=8, front="微信", foreign={})
        self.assertFalse(free)
        self.assertEqual(reasons, ["8 秒前还有键鼠输入", "前台应用是「微信」"])

    def test_desktop_front_is_not_named_as_a_reason(self):
        # 中文系统上访达显示为「访达」：按名字比会把桌面当成别的应用写进原因（2026-12-03 实锤）
        free, reasons = idle.decide(idle=39, front="访达", foreign={}, is_desktop=True)
        self.assertFalse(free)
        self.assertEqual(reasons, ["39 秒前还有键鼠输入"])
        self.assertEqual(idle.decide(idle=300, front="访达", foreign={}, is_desktop=True), (True, []))

    def test_foreign_window_blocks_regardless_of_input(self):
        free, reasons = idle.decide(idle=9999, front="Finder", foreign={"微信": 2, "Safari": 1})
        self.assertFalse(free)
        self.assertEqual(reasons, ["屏幕上有别的应用的窗口：微信（2 个）、Safari（1 个）"])

    def test_unknown_idle_time_is_treated_as_busy(self):
        free, reasons = idle.decide(idle=-1, front="", foreign={})
        self.assertFalse(free)
        self.assertEqual(reasons, ["读不到键鼠空闲时间（按占用处理）"])

    def test_idle_limit_boundary_is_configurable(self):
        self.assertTrue(idle.decide(120, "访达", {}, idle_limit=120, is_desktop=True)[0])   # 刚好到阈值 = 空闲
        self.assertFalse(idle.decide(119, "访达", {}, idle_limit=120, is_desktop=True)[0])
        self.assertFalse(idle.decide(300, "访达", {}, idle_limit=600, is_desktop=True)[0])


class OwnRunInputTests(unittest.TestCase):
    """冒烟自己的合成输入也算键鼠输入：落在上一轮冒烟的时间窗里就不算有人在用。"""

    WINDOW = (1000.0, 1060.0)   # 上一轮冒烟 1000 开始、1060 结束
    NOW = 1100.0

    def test_input_inside_the_previous_run_window_is_ours(self):
        self.assertTrue(idle.input_belongs_to_own_run(50, self.WINDOW, now=self.NOW))    # 1050：跑的过程中
        self.assertTrue(idle.input_belongs_to_own_run(38, self.WINDOW, now=self.NOW))    # 1062：收尾 + 时钟误差
        self.assertFalse(idle.input_belongs_to_own_run(30, self.WINDOW, now=self.NOW))   # 1070：结束后有人碰了
        self.assertFalse(idle.input_belongs_to_own_run(105, self.WINDOW, now=self.NOW))  # 995：开始之前
        self.assertFalse(idle.input_belongs_to_own_run(50, None, now=self.NOW))          # 没有上一轮记录
        self.assertFalse(idle.input_belongs_to_own_run(-1, self.WINDOW, now=self.NOW))

    def test_decide_ignores_our_own_input_but_keeps_everything_else(self):
        self.assertEqual(idle.decide(idle=50, front="访达", foreign={}, is_desktop=True, own_run=self.WINDOW, now=self.NOW), (True, []))
        # 窗口外的输入照常拦
        free, reasons = idle.decide(idle=30, front="微信", foreign={}, own_run=self.WINDOW, now=self.NOW)
        self.assertEqual((free, reasons), (False, ["30 秒前还有键鼠输入", "前台应用是「微信」"]))
        # 自己的输入不能盖过屏幕上的别的窗口
        free, reasons = idle.decide(idle=50, front="访达", foreign={"微信": 1}, is_desktop=True, own_run=self.WINDOW, now=self.NOW)
        self.assertEqual((free, reasons), (False, ["屏幕上有别的应用的窗口：微信（1 个）"]))

    def test_marker_file_is_read_defensively(self):
        import json, tempfile
        with tempfile.TemporaryDirectory() as temp:
            marker = Path(temp) / "last-run.json"
            self.assertIsNone(idle.last_run_window(marker))                     # 没有文件
            marker.write_text(json.dumps({"run_id": "ui-x", "start": 1000.0, "end": 1060.0}), encoding="utf-8")
            self.assertEqual(idle.last_run_window(marker), (1000.0, 1060.0))
            marker.write_text(json.dumps({"run_id": "ui-x", "start": 1000.0, "end": None}), encoding="utf-8")
            self.assertIsNone(idle.last_run_window(marker))                     # 还没跑完（没写 end）
            marker.write_text("{not json", encoding="utf-8")
            self.assertIsNone(idle.last_run_window(marker))
            marker.write_text(json.dumps({"run_id": "ui-x", "start": 1060.0, "end": 1000.0}), encoding="utf-8")
            self.assertIsNone(idle.last_run_window(marker))                     # 坏记录

class ForeignWindowsTests(unittest.TestCase):
    def test_counts_only_normal_layer_opaque_windows_of_other_apps(self):
        windows = [
            window("微信"),                                   # 命中
            window("微信", width=1366, height=768),           # 命中（全屏窗口也算）
            window("Safari"),                                 # 命中
            window("Quite Note Dev"),                         # 被测应用：放行
            window("Cua Driver"),                             # 证据采集驱动：放行
            window("Python"),                                 # runner 的 Python：放行
            window("Finder"),                                 # 桌面：放行
            window("微信", layer=25),                         # 浮层（菜单 / 状态项）：不算
            window("微信", width=60),                         # 太小：不算
            window("微信", height=20),                        # 太小：不算
            window("微信", alpha=0),                          # 透明：不算
            window("UserNotificationCenter", width=260, height=212, layer=8),   # 系统授权框：任何层都算
        ]
        self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: windows),
                         {"微信": 2, "Safari": 1, "UserNotificationCenter": 1})

    def test_system_prompt_owners_are_busy_even_when_allowed_as_window_owners(self):
        # 2026-12-03：麦克风授权框（UserNotificationCenter，层 8）在屏上挂了 14 分钟，层 0 过滤把它漏了
        windows = [window("UserNotificationCenter", width=260, height=212, layer=8), window("Dock", layer=20)]
        self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: windows), {"UserNotificationCenter": 1})
        self.assertEqual(idle.foreign_windows(owners_allowed=idle.ALLOWED_OWNERS | {"UserNotificationCenter"},
                                              enumerate_windows=lambda: windows), {"UserNotificationCenter": 1})

    def test_notification_banner_canvas_counts_as_busy(self):
        # red on the real frames of 2026-12-05: a persistent "后台项目已添加" alert sat in the
        # test Mac's top-right corner and the layer-0 filter never saw its canvas (layer 23);
        # the owner name follows the system language (通知中心 on the Chinese system)
        for name in ("通知中心", "NotificationCenter"):
            canvas = window(name, width=1440, height=900, layer=23)
            self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: [canvas]), {f"{name}的通知横幅": 1})
            # it is a banner even though the bare owner name is on the allowed list
            self.assertEqual(idle.foreign_windows(owners_allowed=idle.ALLOWED_OWNERS | {name},
                                                  enumerate_windows=lambda: [canvas]), {f"{name}的通知横幅": 1})
        free, reasons = idle.decide(idle=300, front="访达", foreign=idle.foreign_windows(
            enumerate_windows=lambda: [window("通知中心", 1440, 900, layer=23)]), is_desktop=True)
        self.assertFalse(free)
        self.assertIn("通知中心的通知横幅", reasons[0])

    def test_empty_screen_has_nothing_foreign(self):
        self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: []), {})

    def test_allowed_owners_can_be_narrowed(self):
        windows = [window("Finder"), window("Dock")]
        self.assertEqual(idle.foreign_windows(owners_allowed={"Dock"}, enumerate_windows=lambda: windows), {"Finder": 1})


class MainExitCodeTests(unittest.TestCase):
    """退出码是 workflow 判断的唯一依据：0 空闲 / 3 占用（检查本身失败也算占用）。"""

    # `main()` 会读机器上真实的 last-run.json。测试机上刚跑完一轮冒烟时，「200 秒前的输入」正好落在
    # 上一轮的时间窗里，被判成上一轮自己的合成输入——测试结果就取决于这台机器刚才干了什么
    # （2026-12-05 实锤：PR #50 的冒烟 job 紧跟在 PR #48 的冒烟后面跑，工具自测假失败 0 != 3）。
    # 所以这里默认一律当成没有记录，要测记录的逻辑就显式传 own_run。
    _NO_MARKER = object()

    def _main(self, front, idle_seconds, foreign, *extra, bundle="com.tencent.xinWeChat", own_run=_NO_MARKER):
        patches = [mock.patch.object(idle, "front_app", return_value=(front, bundle)),
                   mock.patch.object(idle, "idle_seconds", return_value=idle_seconds),
                   mock.patch.object(idle, "foreign_windows", return_value=foreign),
                   mock.patch.object(idle, "last_run_window", return_value=None if own_run is self._NO_MARKER else own_run)]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        out = io.StringIO()
        with redirect_stdout(out):
            code = idle.main(list(extra))
        return code, out.getvalue()

    def test_free_exits_zero(self):
        code, out = self._main("访达", 600, {}, bundle="com.apple.finder")
        self.assertEqual(code, 0)
        self.assertIn("测试机空闲", out)

    def test_busy_exits_three_and_names_the_reason(self):
        code, out = self._main("微信", 5, {"微信": 1})
        self.assertEqual(code, 3)
        self.assertIn("5 秒前还有键鼠输入", out)
        self.assertIn("微信（1 个）", out)

    def test_json_output_reports_every_signal(self):
        import json
        code, out = self._main("微信", 5, {"微信": 1}, "--json")
        self.assertEqual(code, 3)
        report = json.loads(out)
        self.assertEqual(report["front"], "微信")
        self.assertEqual(report["idle_seconds"], 5)
        self.assertEqual(report["foreign_windows"], {"微信": 1})
        self.assertFalse(report["free"])

    def test_idle_seconds_flag_is_honoured(self):
        self.assertEqual(self._main("Finder", 200, {}, "--idle-seconds", "600", bundle="com.apple.finder")[0], 3)
        self.assertEqual(self._main("Finder", 200, {}, "--idle-seconds", "120", bundle="com.apple.finder")[0], 0)

    def test_the_marker_on_the_machine_does_not_leak_into_main(self):
        # 已知坏样本：机器上有一份 last-run.json，时间窗正好盖住「200 秒前」。测试不许读它——
        # 读了就是 2026-12-05 那种假失败（两轮冒烟前后脚跑，后一轮的工具自测判 0 != 3）。
        import json
        import tempfile
        with tempfile.TemporaryDirectory() as temp:
            marker = Path(temp) / "last-run.json"
            now = idle.time.time()
            marker.write_text(json.dumps({"start": now - 400, "end": now - 10}), encoding="utf-8")
            with mock.patch.object(idle, "LAST_RUN_MARKER", marker):
                # 真函数读的就是这份记录（main 现在按模块变量查路径），样本才是有效的
                self.assertIsNotNone(idle.last_run_window(idle.LAST_RUN_MARKER))
                self.assertEqual(self._main("Finder", 200, {}, "--idle-seconds", "600", bundle="com.apple.finder")[0], 3)

    def test_main_uses_the_marker(self):
        # 没有上一轮记录：45 秒前的输入就是有人在用
        self.assertEqual(self._main("访达", 45, {}, bundle="com.apple.finder")[0], 3)
        code, out = self._main("访达", 45, {}, bundle="com.apple.finder",
                               own_run=(idle.time.time() - 300, idle.time.time() - 10))
        self.assertEqual(code, 0)
        self.assertIn("上一轮冒烟自己的", out)

    def test_front_app_parses_lsappinfo_output(self):
        sample = '"LSDisplayName"="访达"\n"CFBundleIdentifier"="com.apple.finder"\n'
        with mock.patch.object(idle.subprocess, "run", return_value=mock.Mock(stdout=sample)):
            self.assertEqual(idle.front_app(), ("访达", "com.apple.finder"))
        with mock.patch.object(idle.subprocess, "run", return_value=mock.Mock(stdout="")):
            self.assertEqual(idle.front_app(), ("", ""))


if __name__ == "__main__":
    unittest.main()

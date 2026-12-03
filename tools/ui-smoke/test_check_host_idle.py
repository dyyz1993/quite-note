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
        ]
        self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: windows), {"微信": 2, "Safari": 1})

    def test_empty_screen_has_nothing_foreign(self):
        self.assertEqual(idle.foreign_windows(enumerate_windows=lambda: []), {})

    def test_allowed_owners_can_be_narrowed(self):
        windows = [window("Finder"), window("Dock")]
        self.assertEqual(idle.foreign_windows(owners_allowed={"Dock"}, enumerate_windows=lambda: windows), {"Finder": 1})


class MainExitCodeTests(unittest.TestCase):
    """退出码是 workflow 判断的唯一依据：0 空闲 / 3 占用（检查本身失败也算占用）。"""

    def _main(self, front, idle_seconds, foreign, *extra, bundle="com.tencent.xinWeChat"):
        patches = [mock.patch.object(idle, "front_app", return_value=(front, bundle)),
                   mock.patch.object(idle, "idle_seconds", return_value=idle_seconds),
                   mock.patch.object(idle, "foreign_windows", return_value=foreign)]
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

    def test_front_app_parses_lsappinfo_output(self):
        sample = '"LSDisplayName"="访达"\n"CFBundleIdentifier"="com.apple.finder"\n'
        with mock.patch.object(idle.subprocess, "run", return_value=mock.Mock(stdout=sample)):
            self.assertEqual(idle.front_app(), ("访达", "com.apple.finder"))
        with mock.patch.object(idle.subprocess, "run", return_value=mock.Mock(stdout="")):
            self.assertEqual(idle.front_app(), ("", ""))


if __name__ == "__main__":
    unittest.main()

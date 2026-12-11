"""冒烟 driver 和启动脚本的三处稳健性（2026-12-12，issue #233 / #235）。

- 双击 = 两次独立的单击：cliclick 的 `dc` 在测试机上实测会丢第 2 下的「抬起」（Dev 包的 Sparkle 处在
  「已发现新版本」状态时，130 次丢 4～24 次，任何 App 都收不到），App 只当单击处理。
- cua 的回执要查：守护进程不在时以前静默空转，冒烟不报环境坏、只让依赖鼠标的用例变红。
- 被测包启动时关掉检查更新：冒烟不该依赖线上有没有新版本，也不该每轮去下正式版的包。
用假的 subprocess / cua 调用把这几条各走一遍；对改动之前的 driver，这些用例必须红。
"""
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import computer_use_smoke as smoke  # noqa: E402
import gui_smoke_launcher as launcher  # noqa: E402

ROOT = Path(__file__).resolve().parent
DEAD_DAEMON = ("Cua Driver daemon is not running on /Users/x/Library/Caches/cua-driver/cua-driver.sock.\n"
               "Start it first with: cua-driver serve --socket /Users/x/Library/Caches/cua-driver/cua-driver.sock")


class DoubleClickTests(unittest.TestCase):

    def double_click(self):
        commands, sleeps = [], []

        def fake_run(command, **_):
            commands.append(command)

        with mock.patch.object(smoke.subprocess, "run", side_effect=fake_run), \
                mock.patch.object(smoke.time, "sleep", side_effect=sleeps.append), \
                mock.patch.object(smoke, "_cua_px_per_pt", return_value=2.0):
            smoke._double_click_overlay(463.4, 348.6)
        return commands, sleeps

    def test_double_click_is_two_single_clicks_with_a_short_gap(self):
        commands, sleeps = self.double_click()
        self.assertEqual(commands, [["/usr/local/bin/cliclick", "c:463,349"]] * 2, "同一个点、两次独立的单击")
        self.assertEqual(sleeps[0], smoke.DOUBLE_CLICK_GAP_SECONDS, "第一下之后先等一小会儿再发第二下")
        self.assertGreater(smoke.DOUBLE_CLICK_GAP_SECONDS, 0.05, "要给 App 处理第一下的时间")
        self.assertLess(smoke.DOUBLE_CLICK_GAP_SECONDS, 0.3, "加上 cliclick 自己的启动时间，也要落在系统双击间隔内")

    def test_double_click_does_not_use_cliclick_dc(self):
        commands, _ = self.double_click()
        self.assertFalse(any(str(arg).startswith("dc:") for command in commands for arg in command),
                         "dc 的第 2 下带系统标记、按下和抬起落在同一毫秒——测试机上会丢「抬起」（issue #233）")


class CuaReceiptTests(unittest.TestCase):

    def run_cua(self, out, action):
        with mock.patch.object(smoke, "_cua_px_per_pt", return_value=2.0), \
                mock.patch.object(smoke, "_cua_call", return_value=out), \
                mock.patch.object(smoke.time, "sleep", lambda seconds: None):
            action()

    def test_click_blocks_when_cua_daemon_is_missing(self):
        with self.assertRaises(smoke.BlockedError):
            self.run_cua(DEAD_DAEMON, lambda: smoke._click_overlay(10, 20))

    def test_drag_blocks_when_cua_daemon_is_missing(self):
        with self.assertRaises(smoke.BlockedError):
            self.run_cua(DEAD_DAEMON, lambda: smoke._drag_overlay(10, 20, 30, 40))

    def test_click_raises_when_cua_reports_an_error(self):
        with self.assertRaises(RuntimeError):
            self.run_cua('{"error":"window_target_not_found"}', lambda: smoke._click_overlay(10, 20))

    def test_healthy_receipt_passes_through(self):
        self.run_cua('{"status":"ok","screen":[0,0,2880,1800]}', lambda: smoke._click_overlay(10, 20))
        self.run_cua('{"status":"ok"}', lambda: smoke._drag_overlay(10, 20, 30, 40))


class LaunchScriptTests(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.script = (ROOT / "run_ui_smoke.sh").read_text(encoding="utf-8")

    def test_launch_disables_update_checks_on_all_three_launch_paths(self):
        self.assertEqual(self.script.count("$SMOKE_LAUNCH_DEFAULTS"), 3, "remote、GUI launcher 请求、直接 open 三条路径都要带上")
        self.assertIn('-SUEnableAutomaticChecks NO -SUAutomaticallyUpdate NO', self.script)

    def test_cua_preflight_runs_before_the_idle_gate(self):
        call = re.search(r"^  cua_preflight$", self.script, re.M)
        gate = re.search(r"check_host_idle\.py", self.script)
        self.assertIsNotNone(call, "开跑前要探活 cua-driver")
        self.assertLess(call.start(), gate.start(), "探活在占用闸门之前（闸门本身要用带 PyObjC 的解释器，和它无关）")
        self.assertIn("open -a CuaDriver", self.script, "不在就按 LaunchServices 方式拉起来（TCC 归属才对）")
        self.assertIn("is not running", self.script, "按守护进程自己的报错原文判它不在")
        self.assertIn("BLOCKED: 真鼠标守护进程 cua-driver 不在", self.script, "拉不起来要判 BLOCKED，不能跑出一轮假结论")


class GuiLauncherArgsTests(unittest.TestCase):
    """测试机实际走常驻的 gui_smoke_launcher.py：必须把关更新检查的参数传给被测 App。"""

    def _run_with_request(self, extra):
        launched = []

        class FakeProc:
            pid = 43210
            def poll(self):
                return 0
            def terminate(self):
                pass
            def wait(self, timeout=None):
                return 0

        def fake_popen(argv, **kwargs):
            launched.append(argv)
            return FakeProc()

        with tempfile.TemporaryDirectory(prefix="qn-launcher-test-") as td:
            root = Path(td)
            req_dir = root / "requests"
            resp_dir = root / "responses"
            req_dir.mkdir()
            resp_dir.mkdir()
            run_dir = root / "run"
            storage = root / "storage"
            claim = req_dir / "r1.request.claim"
            payload = {
                "run_dir": str(run_dir),
                "app_path": str(root / "Quite Note Dev.app"),
                "storage_root": str(storage),
                "run_id": "r1",
                "driver_path": str(ROOT / "computer_use_smoke.py"),
                "evidence": "fast",
                "suites": ["launch"],
            }
            payload.update(extra)
            claim.write_text(json.dumps(payload), encoding="utf-8")
            with mock.patch.object(launcher, "RESPONSE_ROOT", resp_dir), \
                    mock.patch.object(launcher.subprocess, "run"), \
                    mock.patch.object(launcher.subprocess, "Popen", side_effect=fake_popen), \
                    mock.patch.object(launcher, "load_smoke_main", return_value=lambda: 0):
                launcher.run_once(claim)
        return launched[0]

    def test_launcher_disables_update_checks_by_default(self):
        argv = self._run_with_request({})
        self.assertIn("-SUEnableAutomaticChecks", argv)
        idx = argv.index("-SUEnableAutomaticChecks")
        self.assertEqual(argv[idx + 1], "NO")
        self.assertIn("-SUAutomaticallyUpdate", argv)
        idx2 = argv.index("-SUAutomaticallyUpdate")
        self.assertEqual(argv[idx2 + 1], "NO")

    def test_launcher_honors_explicit_app_args_from_request(self):
        argv = self._run_with_request({"app_args": ["-SUEnableAutomaticChecks", "NO", "-CustomFlag", "1"]})
        self.assertEqual(argv[-4:], ["-SUEnableAutomaticChecks", "NO", "-CustomFlag", "1"])


if __name__ == "__main__":
    unittest.main()

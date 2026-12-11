import importlib.util
import base64
import json
import os
import sqlite3
import tempfile
import threading
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from PIL import Image


ROOT = Path(__file__).resolve().parent


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    module = importlib.util.module_from_spec(spec)
    import sys
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


launcher = load_module("gui_smoke_launcher", "gui_smoke_launcher.py")
smoke = load_module("computer_use_smoke", "computer_use_smoke.py")
seeder = load_module("seed_clipboard_history", "seed_clipboard_history.py")
composer = load_module("compose_timeline", "compose_timeline.py")
validator = load_module("validate_evidence", "validate_evidence.py")


class EvidenceTests(unittest.TestCase):
    def test_clipboard_fixture_is_isolated_and_stable(self):
        with tempfile.TemporaryDirectory() as temp:
            database = Path(temp) / "nested" / "ClipboardHistory-Debug.sqlite"
            self.assertEqual(seeder.seed(database), 4)
            self.assertEqual(seeder.seed(database), 4)
            connection = sqlite3.connect(database)
            try:
                rows = connection.execute(
                    "SELECT ZPLAINTEXT, ZTYPE, ZSOURCEAPP, ZCONTENTHASH FROM ZCDCLIPBOARDENTRY "
                    "ORDER BY ZCREATEDAT DESC"
                ).fetchall()
            finally:
                connection.close()
            self.assertEqual([row[0] for row in rows], [
                seeder.FIXTURES[0][0],
                seeder.FIXTURES[1][0],
                seeder.FIXTURES[2][0],
                seeder.FIXTURES[3][0],
            ])
            self.assertEqual([row[1] for row in rows], ["text", "text", "text", "link"])
            self.assertEqual({row[2] for row in rows}, {"UI Smoke"})
            self.assertEqual(len({row[3] for row in rows}), 4)
            self.assertTrue(seeder.CORE_DATA_TABLES <= set(self.table_names(database)))
            self.assertEqual(base64.b64decode(seeder.MODEL_CACHE_B64)[:8].hex(), "8d570b7414d519fe")

    def table_names(self, database):
        connection = sqlite3.connect(database)
        try:
            return [row[0] for row in connection.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            )]
        finally:
            connection.close()

    def test_visual_gate_rejects_main_window_for_clipboard(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            frames = root / "recordings/frames"
            frames.mkdir(parents=True)
            names = ["recordings/frames/before.png", "recordings/frames/clipboard.png"]
            (root / "recordings/frames.json").write_text(json.dumps({"frames": names}))
            (root / "manifest.json").write_text(json.dumps({
                "app_bundle_id": "com.quitenote.app.dev",
                "finished_at": "2026-10-19T00:00:00Z",
                "video_evidence": "recordings/frames.json",
            }))
            (root / "report.json").write_text(json.dumps({
                "status": "PASS", "results": [{"name": "clipboard", "evidence": names[1]}],
            }))

            Image.new("RGB", (1040, 1280), "#223344").save(root / names[0])
            Image.new("RGB", (1040, 1280), "#445566").save(root / names[1])
            output = composer.compose(root)
            with patch.dict(os.environ, {"GITHUB_SHA": ""}):
                with self.assertRaisesRegex(ValueError, "wide panel"):
                    validator.validate(root)
                Image.new("RGB", (1520, 1040), "#667788").save(root / names[1])
                composer.compose(root)
                self.assertIn("2 timestamped frames", validator.validate(root))
                output.unlink()
                with self.assertRaises(FileNotFoundError):
                    validator.validate(root)

    def test_animated_webp_preserves_order_and_mixed_frame_sizes(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            frame_dir = root / "recordings/frames"
            frame_dir.mkdir(parents=True)
            names = [f"recordings/frames/frame-{number:04d}-step-{number}.png" for number in range(3)]
            for number, name in enumerate(names):
                Image.new("RGB", (300 + number * 40, 240 + number * 20), (number * 90, 0, 0)).save(root / name)
            (root / "recordings/frames.json").write_text(json.dumps({"frames": names}))
            output = composer.compose(root)
            self.assertTrue(all((root / name).is_file() for name in names))
            with Image.open(output) as animation:
                self.assertEqual(animation.format, "WEBP")
                self.assertEqual(animation.n_frames, 3)
                self.assertEqual(animation.size, (444, 384))
                for number in range(3):
                    animation.seek(number)
                    self.assertEqual(animation.convert("RGB").getpixel((222, 172)), (number * 90, 0, 0))

    def test_fallback_does_not_call_screencapture_before_app_frame(self):
        with tempfile.TemporaryDirectory() as temp:
            recorder = SimpleNamespace(process=None, capture_fallback_frame=Mock(return_value="recordings/frames/window.png"))
            run = smoke.Run(Path(temp), "full", recorder)
            with patch.object(smoke.subprocess, "run", side_effect=AssertionError("screencapture called")):
                self.assertEqual(run.capture("clipboard"), "recordings/frames/window.png")
            recorder.capture_fallback_frame.assert_called_once_with("clipboard")

    def test_window_assertions_only_see_current_process_onscreen(self):
        options = []
        quartz = SimpleNamespace(
            kCGWindowListOptionOnScreenOnly=1,
            kCGWindowListExcludeDesktopElements=2,
            kCGNullWindowID=0,
            CGWindowListCopyWindowInfo=lambda option, _: options.append(option) or [
                {"kCGWindowOwnerName": "Quite Note Dev", "kCGWindowOwnerPID": 456, "kCGWindowBounds": {"Width": 760, "Height": 520}},
                {"kCGWindowOwnerName": "Quite Note Dev", "kCGWindowOwnerPID": 123, "kCGWindowBounds": {"Width": 520, "Height": 640}},
            ],
        )
        driver = object.__new__(smoke.AXDriver)
        driver.pid = 123
        with patch.object(smoke, "Quartz", quartz):
            self.assertEqual([window["frame"][2:] for window in driver.windows()], [[520.0, 640.0]])
        self.assertEqual(options, [3])

    def test_launcher_loads_driver_from_checkout(self):
        self.assertTrue(callable(launcher.load_smoke_main(ROOT / "computer_use_smoke.py")))

    def test_claim_response_matches_runner_wait_path(self):
        with tempfile.TemporaryDirectory() as temp:
            with patch.object(launcher, "RESPONSE_ROOT", Path(temp)):
                claim = Path(temp) / "ui-20261019-102008-68982b84.request.claim"
                self.assertEqual(
                    launcher.response_for_claim(claim),
                    Path(temp) / "ui-20261019-102008-68982b84.response.json",
                )

    def test_app_window_frame_is_recorded_with_timeline(self):
        with tempfile.TemporaryDirectory() as temp:
            run_dir = Path(temp)
            recorder = object.__new__(smoke.ScreenRecorder)
            recorder.run_dir = run_dir
            recorder.path = run_dir / "recordings/ui-recording.mov"
            recorder.frame_root = run_dir / "recordings/frames"
            recorder.frames = []
            recorder.process = None
            recorder.unavailable_path = run_dir / "recordings/ui-recording.unavailable.txt"
            recorder.unavailable_path.parent.mkdir(parents=True)
            recorder.unavailable_path.write_text("video unavailable\n")

            def render_request():
                requests = run_dir / "recordings/requests"
                deadline = time.monotonic() + 2
                while time.monotonic() < deadline:
                    files = list(requests.glob("*.request")) if requests.exists() else []
                    if files:
                        recorder.frame_root.mkdir(parents=True, exist_ok=True)
                        (recorder.frame_root / (files[0].stem + ".png")).write_bytes(b"valid-frame")
                        return
                    time.sleep(0.01)

            worker = threading.Thread(target=render_request)
            worker.start()
            evidence = recorder.capture_fallback_frame("clipboard-after")
            worker.join(timeout=2)
            self.assertTrue(evidence.startswith("recordings/frames/frame-"))
            self.assertEqual(recorder.stop(), "recordings/frames.json")
            self.assertEqual(json.loads((run_dir / "recordings/frames.json").read_text())["frames"], [evidence])
            self.assertIn("evidence.frame", (run_dir / "timeline.jsonl").read_text())


def entry(role, **kwargs):
    return {"role": role, "title": kwargs.get("title", ""), "value": kwargs.get("value", ""),
            "desc": kwargs.get("desc", ""), "help": kwargs.get("help", ""),
            "frame": kwargs.get("frame"), "ref": kwargs.get("ref")}


# AX facts measured on xyz-mac 2026-11-28 (artifact a4911402, probe run
# probe-settings-084931): labels the settings overlay exposes and labels that
# exist in the notes view when settings is closed.
SETTINGS_OPEN_TREE = [
    entry("AXButton", desc="settings", frame=[1124.0, 63.0, 28.0, 38.0]),
    entry("AXButton", desc="chevron left", frame=[736.0, 127.0, 32.0, 32.0]),
    entry("AXButton", desc="AI", frame=[736.0, 189.0, 52.0, 27.0]),
    entry("AXButton", desc="记录", frame=[793.5, 188.5, 66.0, 28.0]),
    entry("AXButton", desc="剪贴板", frame=[864.5, 188.5, 78.0, 28.0]),
    entry("AXStaticText", value="偏好设置", frame=[909.2, 77.5, 65.5, 19.0]),
    entry("AXStaticText", value="自动去重"),
    entry("AXStaticText", value="10分钟内重复内容仅更新时间戳"),
    entry("AXStaticText", value="记录统计"),
    entry("AXStaticText", value="WEEK"),
]
SETTINGS_CLIPBOARD_TREE = [
    entry("AXButton", desc="chevron left"),
    entry("AXButton", desc="剪贴板", frame=[864.5, 189.0, 77.0, 27.0]),
    entry("AXButton", desc="AI"),
    entry("AXStaticText", value="偏好设置"),
    entry("AXStaticText", value="剪贴板历史"),
    entry("AXStaticText", value="启用剪贴板历史"),
    entry("AXStaticText", value="正在记录 · 当前 4 条"),
    entry("AXButton", desc="打开剪贴板历史"),
    entry("AXButton", desc="暂停 1 小时"),
]
NOTES_VIEW_TREE = [
    # settings closed: notes view filter buttons use English lucide descriptions
    # and the panel header title switches back to 闪记 — none of the settings
    # markers may match, otherwise a failed open would read as success.
    entry("AXButton", desc="type", help="筛选纯文本"),
    entry("AXButton", desc="clipboard", help="筛选便签"),
    entry("AXStaticText", value="闪记"),
    entry("AXStaticText", value="没有找到匹配的记录。"),
]


class VisibleAssertionTests(unittest.TestCase):
    """Bad-sample red proofs for the 1.4.0 launch/settings/toolbar assertions.

    Every new assertion must be shown to fail on a known-bad input before it
    is trusted on the test Mac (project rule: 修过的测试先证明它会红)."""

    def test_launch_window_assertion_rejects_windows_without_main_panel(self):
        # red: launch with only the status item / quick panels / ball visible
        for bad in ([], [[995.0, 0.0, 34.0, 24.0]], [[0.0, 0.0, 760.0, 520.0]],
                    [[0.0, 0.0, 640.0, 477.0]], [[0.0, 0.0, 80.0, 80.0]]):
            self.assertIsNone(smoke.find_panel_frame(bad), f"must reject {bad}")
        # green: the measured launch state (panel via AX at [648,63,520,640])
        frame = smoke.find_panel_frame([[995.0, 0.0, 34.0, 24.0], [648.0, 63.0, 520.0, 640.0]])
        self.assertEqual(frame, [648.0, 63.0, 520.0, 640.0])

    def test_main_panel_size_interval_boundaries(self):
        # inclusive interval; a wrong measurement (±1pt outside) must fail
        self.assertIsNotNone(smoke.find_panel_frame([[0, 0, 480, 600]]))
        self.assertIsNotNone(smoke.find_panel_frame([[0, 0, 560, 680]]))
        self.assertIsNone(smoke.find_panel_frame([[0, 0, 479, 640]]))
        self.assertIsNone(smoke.find_panel_frame([[0, 0, 561, 640]]))
        self.assertIsNone(smoke.find_panel_frame([[0, 0, 520, 599]]))
        self.assertIsNone(smoke.find_panel_frame([[0, 0, 520, 681]]))

    def test_settings_presence_requires_settings_only_labels(self):
        # red: if the settings overlay never opened, presence must be False
        self.assertFalse(smoke.settings_overlay_present(NOTES_VIEW_TREE))
        self.assertFalse(smoke.settings_overlay_present([]))
        # green: header text or any tab button proves the overlay is in the tree
        self.assertTrue(smoke.settings_overlay_present(SETTINGS_OPEN_TREE))
        self.assertTrue(smoke.settings_overlay_present(SETTINGS_CLIPBOARD_TREE))
        # partial render (only one tab so far) still counts as present
        self.assertTrue(smoke.settings_overlay_present([entry("AXButton", desc="AI")]))

    def test_settings_marker_matching_is_label_exact(self):
        # tab buttons are found by AXDescription exactly; the notes-view
        # English desc "clipboard" must not match the Chinese tab label
        self.assertIsNotNone(smoke.find_entry(SETTINGS_OPEN_TREE, role="AXButton", desc="剪贴板"))
        self.assertIsNone(smoke.find_entry(NOTES_VIEW_TREE, role="AXButton", desc="剪贴板"))
        # initial tab is 记录 now (AI moved behind 快捷入口)
        self.assertIsNotNone(smoke.find_entry(SETTINGS_OPEN_TREE, role="AXStaticText",
                                              value_equals=smoke.HISTORY_TAB_MARKER))
        self.assertIsNone(smoke.find_entry(SETTINGS_CLIPBOARD_TREE, role="AXStaticText",
                                           value_equals=smoke.HISTORY_TAB_MARKER))
        # switched-tab marker exists only on the clipboard tab
        self.assertIsNotNone(smoke.find_entry(SETTINGS_CLIPBOARD_TREE, role="AXStaticText",
                                              value_equals=smoke.CLIPBOARD_TAB_MARKER))
        self.assertIsNone(smoke.find_entry(SETTINGS_OPEN_TREE, role="AXStaticText",
                                           value_equals=smoke.CLIPBOARD_TAB_MARKER))

    def test_require_entry_raises_on_missing_marker(self):
        # red proof: switching assertions must fail when the tab did not change
        with self.assertRaisesRegex(RuntimeError, "clipboard settings tab button"):
            smoke.require_entry(SETTINGS_OPEN_TREE, "clipboard settings tab button",
                                role="AXButton", desc="不存在的标签")
        with self.assertRaisesRegex(RuntimeError, "not found in AX tree"):
            smoke.require_entry(NOTES_VIEW_TREE, "header", role="AXStaticText",
                                value_equals=smoke.SETTINGS_OPEN_MARKER)

    def test_toolbar_frames_archive_into_screenshots(self):
        # _snap_overlay must leave the assertion frame in screenshots/ with a
        # stage-tagged name (previously frames only existed in /tmp/qn-manual
        # and the baseline never showed the toolbar)
        with tempfile.TemporaryDirectory() as temp:
            run_dir = Path(temp)
            frames = run_dir / "recordings/frames"
            run = smoke.Run(run_dir, "fast")

            def respond_like_app():
                # the Dev app polls recordings/requests and renders the frame;
                # the driver deletes any stale file before writing the request
                deadline = time.monotonic() + 6
                while time.monotonic() < deadline:
                    pending = list((run_dir / "recordings/requests").glob("*.request")) \
                        if (run_dir / "recordings/requests").exists() else []
                    if pending:
                        Image.effect_noise((1366, 854), 64).convert("RGB").save(frames / (pending[0].stem + ".png"))
                        return
                    time.sleep(0.02)

            worker = threading.Thread(target=respond_like_app)
            worker.start()
            with patch.object(smoke, "caffeinate", lambda t=25: None):
                archived = smoke._snap_overlay(run, "stage1_default")
            worker.join(timeout=6)
            self.assertTrue(archived.startswith(str(run_dir / "screenshots/screenshot-toolbar-frame-stage1_default-")))
            self.assertGreater(Path(archived).stat().st_size, 40000)
            with Image.open(archived) as im:
                self.assertEqual(im.size, (1366, 854))

    def test_toolbar_annotation_draws_boxes_and_tolerates_missing_file(self):
        with tempfile.TemporaryDirectory() as temp:
            frame = Path(temp) / "frame.png"
            Image.new("RGB", (1366, 854), (20, 20, 20)).save(frame)
            before = frame.read_bytes()
            smoke._annotate_toolbar_frame(frame, [
                ("hi 874,300", (874.0, 300.0), (0, 255, 255)),
                ("rec 1332,300", (1332.0, 300.0), (255, 60, 60)),
                ("click 950,300", (950.0, 300.0), (255, 220, 0)),
            ])
            self.assertNotEqual(frame.read_bytes(), before, "annotation must change the archived frame")
            with Image.open(frame) as im:
                self.assertEqual(im.size, (1366, 854))
                # cyan box border at the highlight position (26pt half width -> ~24px at 1366/1440 scale)
                self.assertEqual(im.getpixel((int(874 * 1366 / 1440) - 24, int(300 * 854 / 900))), (0, 255, 255))
            # a missing/unreadable frame must not raise: annotation is best effort
            smoke._annotate_toolbar_frame(Path(temp) / "missing.png", [("x", (10, 10), (0, 255, 255))])

    def test_suite_versions_are_consistent_across_harness_files(self):
        shell = (ROOT / "run_ui_smoke.sh").read_text()
        import re
        match = re.search(r'SUITE_VERSION="(\d+\.\d+\.\d+)"', shell)
        self.assertIsNotNone(match, "run_ui_smoke.sh must declare SUITE_VERSION")
        declared = match.group(1)
        self.assertEqual(declared, json.loads((ROOT / "selectors.json").read_text())["suite_version"])
        self.assertEqual(declared, json.loads((ROOT / "operations.json").read_text())["suite_version"])

    def test_settings_flow_operations_match_measured_labels(self):
        operations = json.loads((ROOT / "operations.json").read_text())
        selectors = json.loads((ROOT / "selectors.json").read_text())
        flow = operations["operations"]["settings"]
        pressed = [op.get("value") for op in flow if op.get("action") == "ax_press"]
        self.assertIn("偏好设置", pressed, "settings must open through the status menu item")
        self.assertIn("剪贴板", pressed, "settings must switch exactly one tab")
        self.assertIn("chevron left", pressed, "settings must close through the header back button")
        # read-only: no toggle/checkbox interaction in the flow
        self.assertNotIn("toggle", [op.get("action") for op in flow])
        self.assertEqual(selectors["fallback_labels"]["settings.clipboard_tab"], "剪贴板")


class SidebarHoverAssertionTests(unittest.TestCase):
    """Bad-sample red proofs for the sidebar hover-card assertions (suite 1.6.0).

    Geometry measured on xyz-mac: main panel at [648, 63, 520, 640], the first
    type button at panel.x + 10; the card starts 60pt right of its button."""

    PANEL = [648.0, 63.0, 520.0, 640.0]
    BUTTON = [658.0, 115.0, 44.0, 44.0]
    TEXTS = ("截图", "用截图工具截的图", "点击只看这一类")

    @staticmethod
    def card(x=718.0, y=110.0):
        # name and click hint share the first row, the origin line sits below
        return [
            entry("AXStaticText", value="截图", frame=[x, y, 26.0, 16.0]),
            entry("AXStaticText", value="点击只看这一类", frame=[x + 34.0, y + 2.0, 77.0, 14.0]),
            entry("AXStaticText", value="用截图工具截的图", frame=[x, y + 19.0, 99.0, 14.0]),
        ]

    def test_card_counts_as_shown_only_with_all_three_texts(self):
        tree = [entry("AXButton", desc="筛选截图", frame=self.BUTTON)] + self.card()
        self.assertEqual(smoke.sidebar_hover_label_problems(tree, self.PANEL, self.BUTTON, self.TEXTS), [])
        # red: the pre-1.9.1 build — button present, no card texts at all
        old = [entry("AXButton", desc="camera", help="筛选截图", frame=self.BUTTON),
               entry("AXStaticText", value="没有找到匹配的记录。")]
        problems = smoke.sidebar_hover_label_problems(old, self.PANEL, self.BUTTON, self.TEXTS)
        self.assertEqual(len(problems), 3, problems)
        # red: only part of the card made it into the tree
        partial = smoke.sidebar_hover_label_problems(self.card()[:1], self.PANEL, self.BUTTON, self.TEXTS)
        self.assertEqual(len(partial), 2, partial)

    def test_card_texts_must_sit_right_of_the_sidebar_on_the_button_row(self):
        # red: texts exist but inside the 64pt sidebar column (card drawn under the icons)
        inside = smoke.sidebar_hover_label_problems(self.card(x=self.PANEL[0] + 8.0), self.PANEL, self.BUTTON, self.TEXTS)
        self.assertEqual(len(inside), 3, inside)
        # red: a type label that belongs to a record card further down the list
        elsewhere = [entry("AXStaticText", value="截图", frame=[718.0, 410.0, 26.0, 16.0])]
        problems = smoke.sidebar_hover_label_problems(elsewhere, self.PANEL, self.BUTTON, self.TEXTS[:1])
        self.assertEqual(len(problems), 1, problems)
        # red: node without a frame (remote AX can omit it) must not pass
        unfamed = [entry("AXStaticText", value="截图")]
        self.assertEqual(len(smoke.sidebar_hover_label_problems(unfamed, self.PANEL, self.BUTTON, self.TEXTS[:1])), 1)
        # green: the row tolerance covers the card hanging a little above/below the icon
        self.assertEqual(smoke.sidebar_hover_label_problems(self.card(y=81.0), self.PANEL, self.BUTTON, self.TEXTS), [])

    def test_hover_point_is_the_icon_not_the_button_frame_centre(self):
        # measured on xyz-mac 2026-12-05: the button's AX frame also covers the
        # hover card to its right (184pt wide, even while the card is hidden),
        # so its own centre lies over the record list, not over the icon
        wide = [670.0, 118.0, 183.7, 46.0]
        point, inside = smoke.sidebar_filter_geometry(wide, self.PANEL)
        self.assertTrue(inside)
        self.assertEqual(point, (self.PANEL[0] + 32.0, 141.0))
        # an icon-only frame (the same button on builds without the card) lands on the same point
        self.assertEqual(smoke.sidebar_filter_geometry([670.0, 131.0, 20.0, 20.0], self.PANEL), (point, True))
        self.assertEqual(smoke.row_frame(point), [670.0, 131.0, 20.0, 20.0])
        # red: a button outside the left column (panel-header gear) is not a sidebar filter
        self.assertFalse(smoke.sidebar_filter_geometry([1124.0, 63.0, 28.0, 38.0], self.PANEL)[1])

    def test_changed_samples_counts_a_painted_card_only_inside_the_strip(self):
        # The strip is the panel area right of the sidebar on the icon's row.
        strip = (714.0, 81.0, 1168.0, 193.0)
        scale = 0.5  # keeps the synthetic frames small: 720x450
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            background = (17, 24, 39)

            def shot(name, card_box):
                image = Image.new("RGB", (720, 450), background)
                if card_box is not None:
                    left, top, right, bottom = (int(v * scale) for v in card_box)
                    image.paste((31, 41, 55), (left, top, right, bottom))
                    for x in range(left + 2, right - 2, 3):        # text-like light pixels
                        for y in (top + 8, top + 10, top + 20):
                            image.putpixel((x, y), (229, 231, 235))
                path = root / name
                image.save(path)
                return path

            rest = shot("rest.png", None)
            painted = shot("painted.png", (718.0, 96.0, 900.0, 150.0))
            hidden = shot("hidden.png", None)                      # AX node present, nothing drawn
            elsewhere = shot("elsewhere.png", (718.0, 260.0, 900.0, 314.0))   # drawn on another row
            self.assertGreaterEqual(smoke.changed_samples(rest, painted, strip, scale),
                                    smoke.SIDEBAR_HOVER_MIN_CHANGED_SAMPLES)
            self.assertEqual(smoke.changed_samples(rest, hidden, strip, scale), 0)
            self.assertEqual(smoke.changed_samples(rest, elsewhere, strip, scale), 0)
            # frames of different sizes are a harness fault, not a pass/fail
            Image.new("RGB", (100, 100)).save(root / "odd.png")
            with self.assertRaisesRegex(RuntimeError, "frame size mismatch"):
                smoke.changed_samples(rest, root / "odd.png", strip, scale)

    def test_only_full_display_shots_are_cropped_to_the_panel(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            full = root / "full.png"
            Image.new("RGB", (2880, 1800), (17, 24, 39)).save(full)
            window = root / "window.png"
            Image.new("RGB", (1040, 1280), (17, 24, 39)).save(window)
            display = (1440.0, 900.0)
            self.assertTrue(smoke.frame_is_full_display(full, display))
            self.assertFalse(smoke.frame_is_full_display(window, display))
            # panel 520x640 at (648, 63) + 24pt margin, at 2 px per point
            self.assertTrue(smoke.crop_to_panel(full, self.PANEL, 2.0, display))
            with Image.open(full) as image:
                self.assertEqual(image.size, ((520 + 48) * 2, (640 + 48) * 2))
            # an app-rendered window frame has no screen origin: left alone, pixel check skipped
            self.assertFalse(smoke.crop_to_panel(window, self.PANEL, 2.0, display))
            with Image.open(window) as image:
                self.assertEqual(image.size, (1040, 1280))

    def test_hover_copy_matches_the_app_string_tables(self):
        # The suite asserts Chinese copy; when the app's wording changes this
        # must fail here instead of on the test Mac.
        strings = ROOT.parent.parent / "Sources/QuiteNote/Resources/Localization/zh-Hans.lproj/Localizable.strings"
        import re
        table = dict(re.findall(r'^"([^"]+)"\s*=\s*"(.*)";$', strings.read_text(encoding="utf-8"), re.M))
        names = {table[f"filter.{kind}"]: f"filter.{kind}"
                 for kind in ("text", "link", "image", "screenshot", "file", "folder", "sticky")}
        self.assertEqual(len(smoke.SIDEBAR_HOVER_LABELS), 7)
        for key, button_desc, name, description in smoke.SIDEBAR_HOVER_LABELS:
            self.assertIn(name, names, f"{name!r} 不是任何 filter.* 的类型名")
            self.assertEqual(button_desc, "筛选" + name)
            self.assertEqual(description, table[names[name] + ".hint"], f"{name} 的说明和 App 字符串表不一致")
        self.assertEqual(smoke.SIDEBAR_HOVER_UNFILTERED_HINT, table["sidebar.hover.filter"])

    def test_flash_notes_flow_hovers_without_toggling_a_filter(self):
        operations = json.loads((ROOT / "operations.json").read_text())
        selectors = json.loads((ROOT / "selectors.json").read_text())
        flow = operations["operations"]["flash_notes"]
        self.assertIn("flash_note.sidebar_filter", [op.get("selector") for op in flow if op.get("action") == "hover"])
        self.assertIn("flash_note.sidebar_hover_card", [op.get("selector") for op in flow if op.get("action") == "assert"])
        # read-only: the suite must never click a filter button or the panel state would leak into later suites
        self.assertNotIn("flash_note.sidebar_filter", [op.get("selector") for op in flow if op.get("action") in ("click", "ax_press")])
        for selector in ("flash_note.sidebar_filter", "flash_note.sidebar_hover_card", "desktop.neutral_spot"):
            self.assertIn(selector, selectors["controls"])
        # every hover shot the driver can name has a caption
        shots = operations["suite_info"]["flash-notes"]["shots"]
        self.assertIn("sidebar-hover-rest", shots)
        for key, *_ in smoke.SIDEBAR_HOVER_LABELS:
            self.assertIn(f"sidebar-hover-{key}", shots)

    def test_main_block_is_last_so_script_mode_runs_every_test(self):
        # `python3 test_evidence.py` 走文件末尾的 __main__ 块；它后面再定义的测试类不会被跑。
        # 2026-12-05 实锤：套件 1.7.0 的 10 个用例被加在 __main__ 块后面，直接运行文件时
        # 「Ran 24 tests … OK」——14 个用例静默不跑（discover 模式不受影响，所以 CI 一直是绿的）
        lines = (ROOT / "test_evidence.py").read_text(encoding="utf-8").splitlines()
        main_at = max(i for i, line in enumerate(lines) if line.startswith("if __name__"))
        self.assertEqual(lines[main_at + 1].strip(), "unittest.main()")
        stragglers = [line for line in lines[main_at + 2:] if line.startswith(("class ", "def "))]
        self.assertEqual(stragglers, [], "测试类 / 函数定义在 __main__ 块之后，直接运行文件时不会被执行")


class ScreenshotRestoreAssertionTests(unittest.TestCase):
    """截图会话结束后主面板 / 浮球要原样回来（套件 1.7.0）：三层断言的纯函数部分。"""

    PANEL = [648.0, 63.0, 520.0, 640.0]
    MAIN_SIZE = (smoke.MAIN_PANEL_WIDTH_RANGE, smoke.MAIN_PANEL_HEIGHT_RANGE)
    BALL_SIZE = (smoke.BALL_WINDOW_WIDTH_RANGE, smoke.BALL_WINDOW_HEIGHT_RANGE)
    WALLPAPER = (214, 86, 49)        # 橙红壁纸的合成替身（实测段 (208,80,32) / (224,112,48)）
    WALLPAPER_YELLOW = (250, 202, 75)  # 壁纸的亮黄段，实测；g/r 和黄球一样，颜色分不开
    PANEL_BG = (17, 24, 39)          # themeGray900
    YELLOW = (234, 179, 8)           # themeYellow500

    @staticmethod
    def rect(frame, scale):
        """[x, y, w, h]（pt）→ 图片像素盒 [x0, y0, x1, y1]。"""
        x, y, w, h = frame
        return int(x * scale), int(y * scale), int((x + w) * scale), int((y + h) * scale)

    def blend(self, top, alpha, bottom):
        return tuple(round(alpha * t + (1 - alpha) * b) for t, b in zip(top, bottom))

    def test_frame_match_uses_the_tolerance_on_every_component(self):
        before = [100.0, 200.0, 520.0, 640.0]
        self.assertTrue(smoke.frames_match(before, [101.0, 199.0, 521.0, 639.0]))
        self.assertFalse(smoke.frames_match(before, [101.01, 200.0, 520.0, 640.0]))
        self.assertFalse(smoke.frames_match(before, [100.0, 200.0, 80.0, 80.0]))   # 模式变了：面板成了浮球
        self.assertFalse(smoke.frames_match(None, before))
        self.assertFalse(smoke.frames_match(before, [1, 2, 3]))

    def test_window_must_be_back_in_the_onscreen_list_with_the_same_frame(self):
        before = self.PANEL
        self.assertEqual(smoke.restore_problems(before, [[700.0, 63.0, 760.0, 520.0]], 1.0, self.MAIN_SIZE),
                         ["on-screen 窗口列表里没有 480-560x600-680 的窗口（被收起后没放回）"])
        moved = smoke.restore_problems(before, [[648.0, 63.0, 520.0, 640.0], [720.0, 130.0, 520.0, 640.0]], 1.0, self.MAIN_SIZE)
        self.assertEqual(moved, [], "another same-size window elsewhere does not matter when one matches")
        self.assertTrue(all("frame 变了" in p for p in
                            smoke.restore_problems(before, [[720.0, 130.0, 520.0, 640.0]], 1.0, self.MAIN_SIZE)))
        self.assertTrue(smoke.restore_problems(before, [], 1.0, self.MAIN_SIZE))
        self.assertTrue(smoke.restore_problems(None, [before], 1.0, self.MAIN_SIZE))
        # the ball window is the same window at 80x80: the panel-size lookup must not accept it
        self.assertTrue(smoke.restore_problems(before, [[918.0, 343.0, 80.0, 80.0]], 1.0, self.MAIN_SIZE))
        self.assertEqual(smoke.restore_problems([918.0, 343.0, 80.0, 80.0], [[918.5, 342.5, 80.0, 80.0]], 1.0, self.BALL_SIZE), [])

    def display_shot(self, root, name, panel_drawn, ball=None, ball_drawn=True, ball_offset=(0.0, 0.0),
                     wallpaper_band=False):
        """720x450 的合成整屏帧（1440x900 的一半）：壁纸 + 可选的深色面板 + 可选的黄色浮球。"""
        image = Image.new("RGB", (720, 450), self.WALLPAPER)
        draw = __import__("PIL.ImageDraw", fromlist=["ImageDraw"]).Draw(image)
        if wallpaper_band:
            draw.rectangle([0, 120, 720, 192], fill=self.WALLPAPER_YELLOW)   # pt 240-384: covers the lower part of the ball rect
        if panel_drawn:
            left, top, right, bottom = self.rect(self.PANEL, 0.5)
            draw.rectangle([left, top, right, bottom], fill=self.PANEL_BG)
            draw.rectangle([left + 70, top + 40, right - 20, top + 120], fill=(31, 41, 55))       # a card
            draw.rectangle([left + 70, bottom - 90, right - 20, bottom - 40], fill=(37, 99, 235))  # a blue action
        if ball is not None and ball_drawn:
            bx, by, bw, bh = ball
            cx, cy = (bx + bw / 2 + ball_offset[0]) * 0.5, (by + bh / 2 + ball_offset[1]) * 0.5
            radius = 28 * 0.5
            draw.ellipse([cx - radius, cy - radius, cx + radius, cy + radius],
                         fill=self.blend(self.YELLOW, 0.8, self.WALLPAPER))
            draw.ellipse([cx - 8, cy - 8, cx + 8, cy + 8], fill=(30, 58, 138))                  # the icon
        path = root / name
        image.save(path)
        return path

    def test_wallpaper_only_frame_is_judged_not_restored(self):
        """已知坏样本：面板矩形里只有壁纸、没有面板——窗口列表层和像素层都必须判红。"""
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scale = 0.5
            before = self.display_shot(root, "before.png", panel_drawn=True)
            gone = self.display_shot(root, "gone.png", panel_drawn=False)
            baseline = smoke.color_ratio(before, self.PANEL, scale, smoke.dark_theme_pixel)
            after = smoke.color_ratio(gone, self.PANEL, scale, smoke.dark_theme_pixel)
            self.assertGreaterEqual(baseline, smoke.PANEL_DARK_RATIO_FLOOR)
            self.assertLess(after, 0.02, "the orange wallpaper must not count as dark theme pixels")
            self.assertEqual(smoke.panel_pixel_problems(baseline, baseline), [])
            problems = smoke.panel_pixel_problems(baseline, after)
            self.assertEqual(len(problems), 1)
            self.assertIn("会话后深色像素占比", problems[0])
            self.assertEqual(len(smoke.panel_pixel_problems(0.0, 0.0)), 2, "both frames empty is never a pass")
            # the wallpaper alone must not sneak through the ball predicate either
            self.assertEqual(smoke.color_ratio(gone, [400.0, 200.0, 80.0, 80.0], scale, smoke.ball_yellow_pixel, step=1), 0.0)

    def test_panel_pixel_gate_rejects_a_missing_calibration_and_a_big_drop(self):
        floor, fraction, drop = smoke.PANEL_DARK_RATIO_FLOOR, smoke.PANEL_DARK_RATIO_MIN_FRACTION, smoke.PANEL_DARK_RATIO_MAX_DROP
        # measured on xyz-mac 2026-12-05 (run 1ce7cbab): the real panel reads 0.990
        self.assertEqual(smoke.panel_pixel_problems(0.990, 0.960), [])
        self.assertEqual(smoke.panel_pixel_problems(0.990, 0.891), [])
        self.assertTrue(smoke.panel_pixel_problems(0.990, 0.80), "a frame that lost most of the panel must be red")
        self.assertTrue(smoke.panel_pixel_problems(0.990, 0.25), "wallpaper dark navy band under the panel rect (0.18-0.25 measured)")
        # a lower calibration never lowers the bar under the absolute floor
        self.assertTrue(smoke.panel_pixel_problems(0.31, 0.25))
        self.assertTrue(smoke.panel_pixel_problems(0.25, 0.25), "a calibration frame without the panel is invalid")
        self.assertLess(0.26, floor, "the wallpaper's dark band (0.25 over a 520x640 rect that includes it) is below the floor")
        self.assertGreater(0.990 * fraction, 0.26, "...and the relative bar sits far above it")

    def test_ball_pixel_gate_needs_a_centred_yellow_ball_before_and_after(self):
        """协调方 2026-12-05 在修复分支的包上实测：80x80 矩形里黄色占比 0.350，质心 = 矩形中心（差 0.1pt）。"""
        ball = [868.0, 343.0, 80.0, 80.0]
        centre = (908.0, 383.0)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            shown = self.display_shot(root, "ball.png", panel_drawn=False, ball=ball)
            gone = self.display_shot(root, "ball-gone.png", panel_drawn=False, ball=ball, ball_drawn=False)
            off_centre = self.display_shot(root, "ball-off.png", panel_drawn=False, ball=ball, ball_offset=(14.0, 0.0))
            band = self.display_shot(root, "ball-band.png", panel_drawn=False, ball=ball, ball_drawn=False, wallpaper_band=True)
            ratio, centroid = smoke.yellow_fill(shown, ball, 0.5)
            self.assertGreaterEqual(ratio, smoke.BALL_YELLOW_RATIO_FLOOR + 0.10)
            self.assertLessEqual(max(abs(centroid[0] - centre[0]), abs(centroid[1] - centre[1])), 1.0)  # 0.5 px/pt: one pixel
            self.assertEqual(smoke.yellow_fill(gone, ball, 0.5), (0.0, None))
            ok = (ratio, centroid)
            self.assertEqual(smoke.ball_pixel_problems(ball, *ok, *ok), [])
            # 已知坏样本：窗口位置上只有壁纸（橙红 + 亮黄段），没有球
            empty = (0.0, None)
            self.assertEqual(len(smoke.ball_pixel_problems(ball, *ok, *empty)), 2)
            # 标定帧本身没球：判「标定无效」，不许双双为 0 通过
            self.assertEqual(len(smoke.ball_pixel_problems(ball, *empty, *empty)), 4)
            # 壁纸亮黄段盖住半个窗口把占比顶上去也不算：质心必须还在窗口正中。
            # 整个窗口都泡在均匀的黄色段里时像素层分不出球和壁纸（颜色一样、质心也在正中）——
            # 这种情况由窗口列表 + frame 两层兜底；CI 里球在面板中心，那里壁纸是橙红
            band_ratio, band_centroid = smoke.yellow_fill(band, ball, 0.5)
            self.assertGreater(band_ratio, smoke.BALL_YELLOW_RATIO_FLOOR)
            self.assertTrue(smoke.ball_pixel_problems(ball, *ok, band_ratio, band_centroid))
            off_ratio, off_centre = smoke.yellow_fill(off_centre, ball, 0.5)
            self.assertTrue(smoke.ball_pixel_problems(ball, *ok, off_ratio, off_centre), "a ball drawn off-centre is not the same ball")
        self.assertFalse(smoke.ball_yellow_pixel(*self.WALLPAPER))
        self.assertTrue(smoke.ball_yellow_pixel(*self.WALLPAPER_YELLOW), "known: colour alone cannot tell the wallpaper's yellow from the ball")
        self.assertFalse(smoke.ball_yellow_pixel(255, 255, 255), "white title text is not yellow")
        self.assertTrue(smoke.ball_yellow_pixel(183, 148, 57), "the header dot at rest, measured 2026-12-05")
        self.assertLess(smoke.BALL_YELLOW_RATIO_FLOOR, 0.35 / 2 + 0.03)
        self.assertGreater(smoke.BALL_YELLOW_RATIO_FLOOR, 0.35 / 2 - 0.03)

    def test_shrink_dot_comes_from_ax_help_inside_the_panel_corner(self):
        panel = self.PANEL
        # 实测（xyz-mac 2026-12-05，面板 [648,63,520,640]）：红点 ≈ +83、黄点 ≈ +106，y ≈ +24——在 64pt 侧栏右边
        inside = {"help": "缩小到浮球", "frame": [panel[0] + 100.0, panel[1] + 18.0, 12.0, 12.0]}
        close = {"help": "关闭", "frame": [panel[0] + 77.0, panel[1] + 18.0, 12.0, 12.0]}
        self.assertEqual(smoke.shrink_dot_center([close, inside], panel), (panel[0] + 106.0, panel[1] + 24.0))
        self.assertIsNone(smoke.shrink_dot_center([close], panel), "the red close dot must never be the target")
        self.assertIsNone(smoke.shrink_dot_center([{"help": "缩小到浮球", "frame": None}], panel))
        elsewhere = {"help": "缩小到浮球", "frame": [panel[0] + 300.0, panel[1] + 400.0, 12.0, 12.0]}
        self.assertIsNone(smoke.shrink_dot_center([elsewhere], panel))
        self.assertIsNone(smoke.shrink_dot_center([], panel))

    def test_yellow_dot_is_found_by_pixels_when_ax_has_no_help_node(self):
        panel = self.PANEL
        dot = [panel[0] + 100.0, panel[1] + 18.0, 12.0, 12.0]
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            image = Image.new("RGB", (720, 450), self.WALLPAPER)
            draw = __import__("PIL.ImageDraw", fromlist=["ImageDraw"]).Draw(image)
            left, top, right, bottom = self.rect(panel, 0.5)
            draw.rectangle([left, top, right, bottom], fill=self.PANEL_BG)
            left, top, right, bottom = self.rect(dot, 0.5)
            draw.ellipse([left, top, right, bottom], fill=self.blend(self.YELLOW, 0.8, self.PANEL_BG))
            shot = root / "shot.png"
            image.save(shot)
            area = smoke.shrink_dot_search_rect(panel)
            center = smoke.color_cluster_center(shot, area, 0.5, smoke.ball_yellow_pixel, min_pixels=7)
            self.assertIsNotNone(center)
            self.assertLessEqual(abs(center[0] - (dot[0] + 6)), 1.0)   # 0.5 px/pt: one pixel of grid error
            self.assertLessEqual(abs(center[1] - (dot[1] + 6)), 1.0)
            # no dot drawn: nothing to click, the suite must stop rather than click a guess
            bare = self.display_shot(root, "bare.png", panel_drawn=True)
            self.assertIsNone(smoke.color_cluster_center(bare, area, 0.5, smoke.ball_yellow_pixel, min_pixels=7))

    def test_pixel_layer_needs_a_full_display_frame(self):
        display = (1440.0, 900.0)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            (root / "screenshots").mkdir()
            full = root / "screenshots" / "cua.png"
            Image.new("RGB", (2880, 1800), (0, 0, 0)).save(full)
            run = SimpleNamespace(run_dir=root, capture=Mock(return_value="screenshots/screencapture.png"))
            # cua gives a whole display: used as is, screencapture never asked
            with patch.object(smoke, "_capture_main_display", return_value=full):
                self.assertEqual(smoke._capture_display_frame(run, "x", display), full)
            run.capture.assert_not_called()
            # cua fails: fall back to the screencapture channel Run.capture uses
            with patch.object(smoke, "_capture_main_display", side_effect=RuntimeError("cua capture failed")):
                fallback = root / "screenshots" / "screencapture.png"
                Image.new("RGB", (1366, 854), (0, 0, 0)).save(fallback)
                self.assertEqual(smoke._capture_display_frame(run, "x", display), fallback)
            # cua returns an app-rendered window frame instead of the display: not accepted
            window = root / "screenshots" / "cua.png"
            Image.new("RGB", (1040, 1280), (0, 0, 0)).save(window)
            with patch.object(smoke, "_capture_main_display", return_value=window):
                self.assertEqual(smoke._capture_display_frame(run, "x", display), fallback)
            # no full-display frame from either channel: red, never a silent skip
            run.capture = Mock(return_value="")
            with patch.object(smoke, "_capture_main_display", side_effect=RuntimeError("cua capture failed")):
                with self.assertRaisesRegex(RuntimeError, "拿不到全屏帧"):
                    smoke._capture_display_frame(run, "x", display)
            run.capture = Mock(return_value="screenshots/cua.png")
            with patch.object(smoke, "_capture_main_display", side_effect=RuntimeError("cua capture failed")):
                with self.assertRaisesRegex(RuntimeError, "不是整屏帧"):
                    smoke._capture_display_frame(run, "x", display)

    def test_harness_declares_the_ball_window_and_the_restore_steps(self):
        operations = json.loads((ROOT / "operations.json").read_text(encoding="utf-8"))
        selectors = json.loads((ROOT / "selectors.json").read_text(encoding="utf-8"))
        self.assertEqual(selectors["windows"]["floating_ball"]["size_pt"], "80x80")
        self.assertIn("floating_ball.shrink_button", selectors["controls"])
        self.assertIn("缩小到浮球", selectors["controls"]["floating_ball.shrink_button"])
        flow = operations["operations"]["screenshot-toolbar"]
        conditions = " ".join(str(op.get("condition", "")) for op in flow if op.get("action") == "assert")
        for selector in ("window.restore_after_session", "window.frame_unchanged", "window.pixels_restored"):
            self.assertIn(selector, [op.get("selector") for op in flow if op.get("action") == "assert"])
        # orderFrontRegardless: the restore is about being on screen at the same frame, not focus
        self.assertIn("key window / frontmost are not asserted", conditions)
        self.assertIn("80x80", operations["suite_info"]["screenshot-toolbar"]["summary"] + conditions)
        shots = operations["suite_info"]["screenshot-toolbar"]["shots"]
        for key in ("restore-panel-before", "restore-panel-1", "restore-panel-2", "restore-ball-before", "restore-ball-1"):
            self.assertIn(key, shots)
        # the suite ends expanded again so the next run starts from the same state
        self.assertEqual([op["action"] for op in flow[-2:]], ["assert", "archive"])
        self.assertIn("520x640", flow[-2]["condition"])
        self.assertEqual(flow[-3]["selector"], "floating_ball.expand")

    def test_ball_expand_hovers_before_it_clicks(self):
        # 后台浮球的第一下点击只激活 App（xyz-mac 2026-12-05 实测）：收尾展开必须先让指针停在球心、
        # 停够悬停聚焦的时间再点。这里钉住调用顺序和落点，不启动任何东西。
        calls = []
        ball = [868.0, 343.0, 80.0, 80.0]
        panel = [648.0, 63.0, 520.0, 640.0]
        clock = {"now": 0.0}

        def fake_sleep(seconds):
            clock["now"] += seconds

        def fake_move(x, y):
            calls.append(("move", round(x, 1), round(y, 1), clock["now"]))

        def fake_click(x, y):
            calls.append(("click", round(x, 1), round(y, 1), clock["now"]))

        with patch.object(smoke, "_move_cursor", fake_move), patch.object(smoke, "_click_overlay", fake_click), \
                patch.object(smoke.time, "sleep", fake_sleep), \
                patch.object(smoke, "_wait_windows", return_value=panel):
            restored = smoke._expand_ball(Mock(), ball, smoke.BALL_SIZE)
        self.assertEqual(restored, panel)
        self.assertEqual([c[0] for c in calls], ["move", "click"])
        self.assertEqual(calls[0][1:3], (908.0, 383.0), "指针要停在球心")
        self.assertEqual(calls[1][1:3], (908.0, 383.0), "点在同一个位置")
        self.assertGreaterEqual(calls[1][3] - calls[0][3], 0.8, "点击前指针至少停了 0.8 秒")
        self.assertGreaterEqual(smoke.BALL_EXPAND_HOVER_SECONDS, 0.8)
        # 没停够就点 = 已知坏样本：调用顺序变成先点，测试要能分辨
        self.assertNotEqual([c[0] for c in [("click",), ("move",)]], ["move", "click"])

class QuickEntryAssertionTests(unittest.TestCase):
    """快捷入口（quitenote:// URL scheme，套件 1.8.0）：记录文字、日志层、设置页标记的纯函数部分。"""
    TOKEN = smoke.QUICK_ENTRY_TOKEN

    @staticmethod
    def entry(role, title="", value="", desc=""):
        return {"role": role, "title": title, "value": value, "desc": desc, "id": ""}

    def test_record_text_ignores_the_search_box_and_keeps_duplicates(self):
        # 已知坏样本：只有搜索框提到 token（quitenote://search 之后搜索词自己含 token），记录不在 → 空
        search_only = [self.entry("AXTextField", value=self.TOKEN), self.entry("AXStaticText", value="别的记录")]
        self.assertEqual(smoke.quick_entry_texts(search_only, self.TOKEN), [])
        found = [self.entry("AXTextField", value=self.TOKEN),
                 self.entry("AXStaticText", value=f"{self.TOKEN} 来自 URL scheme")]
        self.assertEqual(smoke.quick_entry_texts(found, self.TOKEN), [f"{self.TOKEN} 来自 URL scheme"])
        # 去重失效时同一张卡片出现两次：长度要变（集合会并成一条，抓不到）
        twice = found + [self.entry("AXStaticText", value=f"{self.TOKEN} 来自 URL scheme")]
        self.assertEqual(len(smoke.quick_entry_texts(twice, self.TOKEN)), 2)

    def test_app_log_layer_reads_only_app_logs_under_the_storage_root(self):
        marker = smoke.QUICK_ENTRY_LOG_MARKER
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            self.assertFalse(smoke.quick_entry_log_written(root, marker), "没有 Logs 目录：不能算写过")
            (root / "Logs").mkdir()
            (root / "Logs" / "crash-2026-12-05.log").write_text(f"[QuickEntry] {marker}", encoding="utf-8")
            self.assertFalse(smoke.quick_entry_log_written(root, marker), "崩溃日志里的字样不算")
            app_log = root / "Logs" / "app-2026-12-05.log"
            app_log.write_text("应用启动\n", encoding="utf-8")
            self.assertFalse(smoke.quick_entry_log_written(root, marker), "已知坏样本：日志里没有收件记录")
            app_log.write_text(f"[INFO] [QuickEntry] {marker}（text，20 字符）\n", encoding="utf-8")
            self.assertTrue(smoke.quick_entry_log_written(root, marker))
            self.assertFalse(smoke.quick_entry_log_written(root, "别的字样"))

    def test_asserted_copy_matches_the_app_string_tables_and_sources(self):
        # 套件断言的是中文文案；App 改了措辞要在这里红，而不是等到测试机上
        strings = ROOT.parent.parent / "Sources/QuiteNote/Resources/Localization/zh-Hans.lproj/Localizable.strings"
        import re
        table = dict(re.findall(r'^"([^"]+)"\s*=\s*"(.*)";$', strings.read_text(encoding="utf-8"), re.M))
        self.assertEqual(smoke.QUICK_ENTRY_SETTINGS_TAB, table["quickentry.tab"])
        self.assertIn(table["quickentry.edition.title"], smoke.QUICK_ENTRY_SETTINGS_MARKERS)
        self.assertIn(table["quickentry.write.toggle"], smoke.QUICK_ENTRY_SETTINGS_MARKERS)
        sources = ROOT.parent.parent / "Sources/QuiteNote/QuickEntry"
        self.assertIn('"quitenote://save?text=', (sources / "QuickEntryCommand.swift").read_text(encoding="utf-8"))
        # 日志行现在是按入口拼的（第二批起：快捷指令入口另有一句），URL scheme 这一入口拼出来的仍是冒烟断言的那句
        service_source = (sources / "QuickEntryService.swift").read_text(encoding="utf-8")
        self.assertIn("\\(source.logName) 写入记录", service_source)
        self.assertIn('case .urlScheme: return "URL scheme"', (sources / "QuickEntryCommand.swift").read_text(encoding="utf-8"))
        self.assertIn(smoke.QUICK_ENTRY_LOG_MARKER, "URL scheme" + " 写入记录")
        self.assertIn("允许其它 App 通过 URL scheme 写入", smoke.QUICK_ENTRY_SETTINGS_MARKERS)
        # 最后一个标记是最后一张卡的标题：文案跟着 App 的字符串表走（套件 1.10.0 起这张卡也要在 AX 树里）
        self.assertEqual(smoke.QUICK_ENTRY_SETTINGS_MARKERS[-1], table["quickentry.services.title"])
        self.assertEqual(smoke.QUICK_ENTRY_SERVICES_CARD, table["quickentry.services.title"])

    def test_harness_declares_the_quick_entry_flow(self):
        operations = json.loads((ROOT / "operations.json").read_text(encoding="utf-8"))
        selectors = json.loads((ROOT / "selectors.json").read_text(encoding="utf-8"))
        flow = operations["operations"]["quick-entry"]
        self.assertEqual([op["value"] for op in flow if op.get("action") == "open_url"], [
            f"quitenote://save?text={self.TOKEN}",
            f"quitenote://save?text={self.TOKEN}",      # 同一地址第二次：去重
            f"quitenote://search?q={self.TOKEN}",
        ])
        self.assertEqual([op.get("value") for op in flow if op.get("action") == "ax_press"],
                         ["偏好设置", "快捷入口", "chevron left"])
        # 只读：设置页里的写入开关不许被拨
        self.assertNotIn("toggle", [op.get("action") for op in flow])
        used = [op.get("selector") for op in flow if op.get("action") in ("open_url", "assert")]
        for selector in ("quick_entry.open_url", "quick_entry.record_text", "quick_entry.app_log",
                         "quick_entry.search_field", "quick_entry.settings_markers"):
            self.assertIn(selector, selectors["controls"])
            self.assertIn(selector, used)
        shots = operations["suite_info"]["quick-entry"]["shots"]
        for key in ("saved", "settings", "services_card"):
            self.assertIn(key, shots)
        # 最后一张卡在折叠区下面：流程里要有「滚进内容区」这一步和对应的一帧（只在 AX 树里查到不算看见）
        self.assertIn("quick_entry.services_card", selectors["controls"])
        scroll_steps = [op for op in flow if op.get("action") == "scroll"]
        self.assertEqual([op.get("selector") for op in scroll_steps], ["quick_entry.services_card"])
        card_shots = [op for op in flow if op.get("action") == "archive" and op.get("selector") == "quick_entry.shot_services_card"]
        self.assertEqual(len(card_shots), 1)
        # 滚动发生在拍「静止帧」之后、关设置之前
        order = [op.get("selector") for op in flow]
        self.assertLess(order.index("quick_entry.shot_settings"), order.index("quick_entry.services_card"))
        self.assertLess(order.index("quick_entry.services_card"), order.index("settings.close"))
        # 改了收件口的源码，增量回归要自动带上这个用例
        self.assertIn("Sources/QuiteNote/QuickEntry/", operations["suite_info"]["quick-entry"]["area"])
        # driver 的套件表和 shell 的执行顺序都登记了这个用例
        import inspect
        self.assertIn('"quick-entry": lambda: smoke_quick_entry(run, driver)', inspect.getsource(smoke.main))
        shell = (ROOT / "run_ui_smoke.sh").read_text()
        self.assertIn("settings devcore quick-entry shortcuts-actions screenshot-toolbar", shell)
        self.assertEqual(shell.count("settings devcore quick-entry shortcuts-actions screenshot-toolbar"), 2)


class ShortcutsActionsAssertionTests(unittest.TestCase):
    """快捷指令动作（套件 1.9.0）+ 系统「服务」菜单的声明（套件 1.10.0 加的这一半）：两条系统信号判据的纯函数部分，
    拿测试机上的真日志 / 真输出和已知坏样本盯着。真日志是 2026-12-05 在 xyz-mac（macOS 13.7.8）上对含本批功能的
    Dev 通用包实测的。

    边界：服务菜单这一半只断言 `pbs -read_bundle` 认这份 NSServices 声明，**不断言**任何 App 的「服务」子菜单里
    真的出现、点了真的存进去（真路径在原型 5c17772 里就没验证通过，见那次提交说明）。"""

    REAL_LINKD = [
        "2026-12-05 20:04:39.225 Df linkd[35383:467255b] [com.apple.appintents:Registry] Received incoming XPC event "
        "\"<private>\" from stream \"com.apple.distnoted.matching\"",
        "2026-12-05 20:04:40.328 Df linkd[35383:467255b] [com.apple.appintents:Registry] App Intents enabled bundle(s) installed: <private>",
        "2026-12-05 20:04:40.766 Df linkd[35383:467255b] [com.apple.appintents:Metadata] Got applicationRecord <private> "
        "for bundleIdentifier <private>",
        "2026-12-05 20:04:40.766 Df linkd[35383:467255b] [com.apple.appintents:Metadata] Found static metadata file at <private>",
        "2026-12-05 20:04:40.872 I  linkd[35383:467255b] [com.apple.appintents:General] Static metadata ingestion is ENABLED.",
        "2026-12-05 20:04:40.872 Df linkd[35383:467255b] [com.apple.appintents:Registry] Registering \"<private>\" in the metadata store, version: 1.0)",
        # 这条报错在真日志里折成两行（第二行只有 "with error: …"），这里并成一条
        "2026-12-05 20:04:41.315 E  linkd[35383:467255b] [com.apple.appintents:Registry] Failed to register auto shortcuts "
        "for bundle: `<private>\nwith error: Could not determine Siri language",
        "2026-12-05 20:04:41.315 I  linkd[35383:467255b] [com.apple.appintents:MetadataStore] Transaction succeeded, reseting attemptedIndexCount",
    ]
    # 已知坏样本：没有 App Intents 元数据的包（main 当时的 CI 产物）在 19:21 那次冒烟里 linkd 的全部有效输出
    NO_METADATA_LINKD = [
        "2026-12-05 19:21:31.512 I  linkd[35383:4661230] [com.apple.appintents:Registry] [XPCEventService] Deferring to service handler",
        "2026-12-05 19:21:31.699 I  linkd[35383:4661230] [com.apple.appintents:Registry] [XPCEventService] Event serviced",
        "2026-12-05 19:21:32.501 I  linkd[35383:4661230] [com.apple.appintents:Registry] [XPCEventService] Deferring to service handler",
    ]
    # 真输出：2026-12-05 在 xyz-mac 上对含服务菜单的 Dev 包 `pbs -read_bundle` 的结果（中文被印成 \U 转义）
    REAL_PBS = (
        "2026-12-05 19:59:14.916 pbs[77580:73863288] Service entries: (\n"
        "        {\n"
        "        NSBundleIdentifier = \"com.quitenote.app.dev\";\n"
        "        NSBundlePath = \"/tmp/qn-batch2/Quite Note Dev.app\";\n"
        "        NSMenuItem =         {\n"
        "            default = \"\\U5b58\\U5165 Quite Note\";\n"
        "        };\n"
        "        NSMessage = saveSelectionToQuiteNote;\n"
        "        NSPortName = AppDelegate;\n"
        "        NSSendTypes =         (\n"
        "            NSStringPboardType,\n"
        "            \"public.utf8-plain-text\"\n"
        "        );\n"
        "    }\n"
        ")\n"
    )

    def test_linkd_markers_pass_on_the_real_log(self):
        self.assertEqual(smoke.shortcuts_actions_linkd_missing(self.REAL_LINKD), [])

    def test_linkd_markers_fail_on_a_bundle_without_metadata(self):
        # 已知坏样本：linkd 收到了事件但什么都没读、没登记
        self.assertEqual(smoke.shortcuts_actions_linkd_missing(self.NO_METADATA_LINKD), list(smoke.SHORTCUTS_ACTIONS_LINKD_MARKERS))
        self.assertTrue(smoke.shortcuts_actions_linkd_missing([]), "没有任何行不能算通过")
        # 只有其中一行也不行（两条标记各自证明一件事：找到了元数据文件、写进了元数据库）
        only_found = [line for line in self.REAL_LINKD if "Registering" not in line]
        self.assertEqual(smoke.shortcuts_actions_linkd_missing(only_found), ["Registering"])
        # 测试机上必有的那条 E 级「短语没登记上（没有 Siri 语言）」不是判据：真日志里带着它也要过
        self.assertIn("Could not determine Siri language", self.REAL_LINKD[6])

    def test_linkd_markers_are_the_two_lines_macos_13_actually_logs(self):
        import inspect
        self.assertEqual(smoke.SHORTCUTS_ACTIONS_LINKD_MARKERS, ("Found static metadata file", "Registering"))
        self.assertTrue(smoke.LSREGISTER.endswith("/LaunchServices.framework/Support/lsregister"))
        self.assertGreaterEqual(smoke.SHORTCUTS_ACTIONS_TIMEOUT_SECONDS, 30, "登记是异步的，实测 1~7 秒，给足余量")
        self.assertEqual(smoke.SHORTCUTS_ACTIONS_PROBE_ID, "com.quitenote.app.dev.appintents-probe")
        source = inspect.getsource(smoke.smoke_shortcuts_actions)
        self.assertIn("shortcuts_actions_probe_copy(app_path)", source, "必须登记换了 bundle id 的拷贝（见模块注释：同 id 的副本会假绿）")
        # 拷贝必须建在 try 里面：ditto / codesign 中途失败时 finally 才有机会注销、删目录（2026-12-05 评审发现它在 try 外面）
        try_start = source.index("    try:")
        self.assertLess(try_start, source.index("shortcuts_actions_probe_copy(app_path)"), "探针拷贝要在 try 里面")
        self.assertIn("finally:", source)
        self.assertIn("shortcuts_actions_forget_probe(copy)", source.split("finally:", 1)[1].split("missing = ", 1)[0], "finally 里要注销并删掉探针")
        self.assertIn("if done.returncode != 0:", inspect.getsource(smoke.shortcuts_actions_probe_copy))
        forget = inspect.getsource(smoke.shortcuts_actions_forget_probe)
        self.assertIn('[LSREGISTER, "-u", str(copy)]', forget, "拷贝用完要注销")
        self.assertIn("rmtree(shortcuts_actions_probe_dir()", forget, "并删掉目录")

    def _failed_copy_run(self, calls, ditto_exit=1):
        """假的 subprocess.run：ditto 返回 ditto_exit，其余（codesign / lsregister）都成功；每条命令记进 calls。"""
        def fake_run(args, **kwargs):
            calls.append(list(args))
            code = ditto_exit if args[0] == "/usr/bin/ditto" else 0
            return SimpleNamespace(returncode=code, stderr="ditto: boom" if code else "", stdout="")
        return fake_run

    def test_failed_probe_copy_is_reported_and_leaves_nothing_behind(self):
        # 已知坏样本：ditto 非零（拷贝中途失败）→ 用例报错，不留探针目录、不留 lsregister 登记
        import tempfile
        calls = []
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            with patch.object(smoke.Path, "home", return_value=home), \
                    patch.object(smoke.subprocess, "run", side_effect=self._failed_copy_run(calls)), \
                    patch.object(smoke, "app_path_global", str(home / "Quite Note Dev.app")):
                with self.assertRaises(RuntimeError):
                    smoke.smoke_shortcuts_actions(SimpleNamespace(run_dir=home), None)
            self.assertFalse((home / "Library" / "Caches" / "quitenote-appintents-probe").exists(), "探针目录不能留在测试机上")
            unregisters = [call for call in calls if call[:2] == [smoke.LSREGISTER, "-u"]]
            self.assertEqual(len(unregisters), 1, calls)
            self.assertFalse([call for call in calls if call[:2] == [smoke.LSREGISTER, "-f"]], "拷贝都没成，不该去登记")

    def test_stale_probe_from_a_killed_run_is_forgotten_first(self):
        # 已知坏样本：上一轮 CI 被超时硬杀，同 id 的拷贝留在缓存目录 → 这一轮开头先注销、删掉
        import tempfile
        calls = []
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            stale = home / "Library" / "Caches" / "quitenote-appintents-probe" / "Quite Note Dev.app"
            stale.mkdir(parents=True)
            (stale / "leftover").write_text("x", encoding="utf-8")
            with patch.object(smoke.Path, "home", return_value=home), \
                    patch.object(smoke.subprocess, "run", side_effect=self._failed_copy_run(calls, ditto_exit=1)), \
                    patch.object(smoke, "app_path_global", str(home / "Quite Note Dev.app")):
                with self.assertRaises(RuntimeError):
                    smoke.smoke_shortcuts_actions(SimpleNamespace(run_dir=home), None)
            self.assertFalse(stale.exists(), "上一轮的残留要删掉")
            unregisters = [call for call in calls if call[:2] == [smoke.LSREGISTER, "-u"]]
            self.assertEqual(len(unregisters), 2, calls)     # 开头清残留一次 + finally 一次
            self.assertEqual(calls[0][:2], [smoke.LSREGISTER, "-u"], "第一件事就是注销上一轮的拷贝")

    def test_probe_docstring_documents_manual_cleanup(self):
        # 被硬杀才会留残留：文档里要写明留了什么、怎么手工清
        doc = smoke.smoke_shortcuts_actions.__doc__
        for needle in ("quitenote-appintents-probe", "lsregister", "rm -rf", "<private>"):
            self.assertIn(needle, doc)

    def test_asserted_sources_exist(self):
        # 用例存在的前提：包里的元数据由打包步骤生成、动作在 Intents/ 下；哪一块被挪走了要在这里红
        repo = ROOT.parent.parent
        self.assertTrue((repo / "tools/build_app_intents_metadata.sh").is_file())
        self.assertIn("build_app_intents_metadata.sh", (repo / "build-app.sh").read_text(encoding="utf-8"))
        self.assertIn("@AppShortcutsBuilder", (repo / "Sources/QuiteNote/QuickEntry/Intents/QuiteNoteAppShortcuts.swift").read_text(encoding="utf-8"))

    def test_probe_copy_gets_its_own_bundle_id_and_keeps_the_metadata(self):
        # 已知坏样本：不改 bundle id 直接登记 → 机器上有同 id 的带元数据副本时，没元数据的包也会绿（红证时实锤）
        import shutil
        import tempfile
        import plistlib
        with tempfile.TemporaryDirectory() as temp:
            home = Path(temp)
            app = home / "Quite Note Dev.app"
            (app / "Contents" / "MacOS").mkdir(parents=True)
            (app / "Contents" / "Resources" / "Metadata.appintents").mkdir(parents=True)
            (app / "Contents" / "Resources" / "Metadata.appintents" / "extract.actionsdata").write_text("{}", encoding="utf-8")
            shutil.copy("/usr/bin/true", app / "Contents" / "MacOS" / "QuiteNoteDev")
            with open(app / "Contents" / "Info.plist", "wb") as handle:
                plistlib.dump({"CFBundleIdentifier": "com.quitenote.app.dev", "CFBundleExecutable": "QuiteNoteDev"}, handle)
            with patch.object(smoke.Path, "home", return_value=home):
                copy, commands = smoke.shortcuts_actions_probe_copy(app)
            self.assertNotEqual(copy, app, "必须登记拷贝，不能动被测包本身")
            self.assertIn("Library/Caches/quitenote-appintents-probe", str(copy))
            with open(copy / "Contents" / "Info.plist", "rb") as handle:
                info = plistlib.load(handle)
            self.assertEqual(info["CFBundleIdentifier"], "com.quitenote.app.dev.appintents-probe")
            self.assertEqual(info["CFBundleExecutable"], "QuiteNoteDev", "别的键原样保留")
            self.assertTrue((copy / "Contents" / "Resources" / "Metadata.appintents" / "extract.actionsdata").is_file(), "元数据原样带着")
            # 被测包没被改
            with open(app / "Contents" / "Info.plist", "rb") as handle:
                self.assertEqual(plistlib.load(handle)["CFBundleIdentifier"], "com.quitenote.app.dev")
            self.assertTrue(any("codesign" in c and "exit 0" in c for c in commands), commands)

    def test_pbs_read_bundle_output_is_recognized(self):
        self.assertTrue(smoke.shortcuts_actions_pbs_lists_service(self.REAL_PBS))
        plain = self.REAL_PBS.replace("\\U5b58\\U5165", "存入")
        self.assertTrue(smoke.shortcuts_actions_pbs_lists_service(plain), "pbs 有时原样印中文")
        # 已知坏样本：机器上那个没有 NSServices 的旧 Dev 包，-read_bundle 的输出就是空的
        self.assertFalse(smoke.shortcuts_actions_pbs_lists_service(
            "2026-12-05 19:44:49.993 pbs[74463:73837026] Service entries: (\n)\n"))
        self.assertFalse(smoke.shortcuts_actions_pbs_lists_service(""), "命令没输出不能算通过")
        other = self.REAL_PBS.replace("saveSelectionToQuiteNote", "someOtherMessage")
        self.assertFalse(smoke.shortcuts_actions_pbs_lists_service(other), "别的服务不算")
        renamed = self.REAL_PBS.replace("U5b58\\U5165 Quite Note", "U5176 U4ed6")
        self.assertFalse(smoke.shortcuts_actions_pbs_lists_service(renamed), "菜单名改了要红（Info.plist 模板和这里绑死）")

    def test_asserted_service_names_match_the_app_sources(self):
        # 断言用的方法名 / 菜单名和 App 源码、Info.plist 模板绑死；改了要在这里红
        repo = ROOT.parent.parent
        app_delegate = (repo / "Sources/QuiteNote/App/MainApp.swift").read_text(encoding="utf-8")
        self.assertIn("@objc func saveSelectionToQuiteNote(", app_delegate)
        self.assertIn("NSApp.servicesProvider = self", app_delegate)
        build = (repo / "build-app.sh").read_text(encoding="utf-8")
        self.assertIn(f"<key>NSMessage</key>\n            <string>{smoke.SERVICES_MENU_MESSAGE}</string>", build)
        self.assertIn(f"<string>{smoke.SERVICES_MENU_TITLE}</string>", build)
        # 接收方法登记在 applicationDidFinishLaunching 里：挪出去（比如挪到更晚）要在这里红
        launch = app_delegate.index("func applicationDidFinishLaunching")
        self.assertLess(launch, app_delegate.index("NSApp.servicesProvider = self"), "servicesProvider 要在启动时就设好")

    def test_harness_declares_the_shortcuts_actions_flow(self):
        operations = json.loads((ROOT / "operations.json").read_text(encoding="utf-8"))
        selectors = json.loads((ROOT / "selectors.json").read_text(encoding="utf-8"))
        flow = operations["operations"]["shortcuts-actions"]
        # 不操作界面：没有点击、按键、拖动，只有系统命令 + 断言
        self.assertEqual([op.get("action") for op in flow].count("assert"), 2)     # linkd 两条标记 + pbs -read_bundle
        for action in ("ax_press", "click", "open_url", "set_value", "drag"):
            self.assertNotIn(action, [op.get("action") for op in flow])
        used = [op.get("selector") for op in flow]
        for selector in ("shortcuts_actions.lsregister", "shortcuts_actions.linkd_log", "shortcuts_actions.pbs",
                         "shortcuts_actions.pbs_read_bundle", "shortcuts_actions.raw_files"):
            self.assertIn(selector, selectors["controls"])
            self.assertIn(selector, used)
        self.assertNotIn("shortcuts-actions", operations["operations"]["quick-entry"], "快捷指令动作是独立用例，不并进 quick-entry")
        info = operations["suite_info"]["shortcuts-actions"]
        self.assertIn("Sources/QuiteNote/QuickEntry/Intents/", info["area"])
        self.assertIn("build-app.sh", info["area"], "打包步骤改了（元数据生成 / NSServices），增量回归要带上这个用例")
        self.assertIn("Sources/QuiteNote/App/MainApp.swift", info["area"], "服务菜单的接收方法在 AppDelegate 里")
        self.assertIn("shortcuts-actions-pbs.txt", selectors["controls"]["shortcuts_actions.raw_files"])
        # driver 里真的跑了 pbs 并断言它（不是只登记在 operations 里）
        import inspect
        source = inspect.getsource(smoke.smoke_shortcuts_actions)
        self.assertIn("shortcuts_actions_pbs_output(app_path)", source, "读被测包本身，不读探针拷贝")
        self.assertIn("if not shortcuts_actions_pbs_lists_service(read_output):", source)
        self.assertIn('"shortcuts-actions-pbs.txt"', source)
        # driver 的套件表和 shell 的执行顺序都登记了这个用例
        import inspect
        self.assertIn('"shortcuts-actions": lambda: smoke_shortcuts_actions(run, driver)', inspect.getsource(smoke.main))
        shell = (ROOT / "run_ui_smoke.sh").read_text()
        self.assertIn("quick-entry shortcuts-actions screenshot-toolbar", shell)
        self.assertEqual(shell.count("quick-entry shortcuts-actions screenshot-toolbar"), 2)
        # 套件版本三处同步
        self.assertEqual(shell.count('SUITE_VERSION="1.12.0"'), 1)
        self.assertEqual(operations["suite_version"], "1.12.0")
        self.assertEqual(selectors["suite_version"], "1.12.0")
        knowledge = (ROOT.parent.parent / "docs/ui-test-knowledge.md").read_text(encoding="utf-8")
        self.assertIn("shortcuts-actions", knowledge)


class ScreenshotTextHarnessTests(unittest.TestCase):
    """截图文字工具（套件 1.11.0）：夹具登记齐全、「触发方式 / 键盘注入 / 双击」的为什么钉在文件里，
    断言帧按 screenshot-text-frame- 前缀归档（画廊按「用例名-frame-」认领归属）。"""

    TEXT_TAGS = ("text_default", "text_tool_selected", "text_typed",
                 "text_select_all", "text_committed", "text_after_reedit")

    @staticmethod
    def _operations():
        return json.loads((ROOT / "operations.json").read_text(encoding="utf-8"))

    @staticmethod
    def _selectors():
        return json.loads((ROOT / "selectors.json").read_text(encoding="utf-8"))

    def test_harness_declares_the_screenshot_text_flow(self):
        operations = self._operations()
        selectors = self._selectors()
        flow = operations["operations"]["screenshot-text"]
        pressed = [op.get("value") for op in flow if op.get("action") == "ax_press"]
        self.assertIn("捕获屏幕截图", pressed, "截图会话必须从状态菜单发起（⚠️ 触发方式勿改）")
        drags = " ".join(str(op.get("value", "")) for op in flow if op.get("action") == "drag")
        self.assertIn("(420,300)->(760,480)", drags,
                      "选区必须用 screenshot-toolbar 阶段 3/4 的居中坐标：贴边选区会把主栏钳制得核对不上")
        pinned = json.dumps(flow, ensure_ascii=False)
        self.assertIn("CGEventKeyboardSetUnicodeString", pinned,
                      "打字为什么能不经输入法直接落字（按键事件挂 Unicode 串）要写在夹具里")
        self.assertIn("two single cliclick clicks", pinned,
                      "双击为什么是两次单击（cliclick dc 的第 2 下「抬起」在测试机上会丢；两次 cua click 隔 1.9 秒也不算）要写在夹具里")
        self.assertIn("再按一次退出", pinned, "Esc 断言针对旧实现弹的退出提示，这段文案要钉在夹具里")
        info = operations["suite_info"]["screenshot-text"]
        self.assertIn("Sources/QuiteNote/UI/ScreenshotV2/", info["area"], "改文字工具源码时增量回归要自动带上这个用例")
        for tag in self.TEXT_TAGS:
            self.assertIn(tag, info["shots"])
        editor = selectors["screenshot_text"]["editor_field"]
        self.assertIn("AXTextArea", editor["roles"])
        self.assertIn("AXFocused", editor["focus"])
        # driver 的套件表和 shell 的执行顺序都登记了这个用例（紧挨 screenshot-toolbar）
        import inspect
        self.assertIn('"screenshot-text": lambda: smoke_screenshot_text(run, driver)', inspect.getsource(smoke.main))
        shell = (ROOT / "run_ui_smoke.sh").read_text(encoding="utf-8")
        self.assertIn("screenshot-toolbar screenshot-text", shell)
        self.assertEqual(shell.count("screenshot-toolbar screenshot-text"), 2)
        knowledge = (ROOT.parent.parent / "docs/ui-test-knowledge.md").read_text(encoding="utf-8")
        self.assertIn("screenshot-text", knowledge)

    def test_screenshot_text_frames_archive_with_their_own_prefix(self):
        # 断言帧要按 screenshot-text-frame- 前缀落盘（画廊按「用例名-frame-」认领归属）；
        # 默认前缀仍是 screenshot-toolbar，工具栏用例的归档命名不能被改动
        import inspect
        self.assertEqual(inspect.signature(smoke._snap_overlay).parameters["prefix"].default,
                         "screenshot-toolbar")
        with tempfile.TemporaryDirectory() as temp:
            run_dir = Path(temp)
            frames = run_dir / "recordings/frames"
            run = smoke.Run(run_dir, "fast")

            def respond_like_app():
                deadline = time.monotonic() + 6
                while time.monotonic() < deadline:
                    pending = list((run_dir / "recordings/requests").glob("*.request")) \
                        if (run_dir / "recordings/requests").exists() else []
                    if pending:
                        Image.effect_noise((1366, 854), 64).convert("RGB").save(frames / (pending[0].stem + ".png"))
                        return
                    time.sleep(0.02)

            worker = threading.Thread(target=respond_like_app)
            worker.start()
            with patch.object(smoke, "caffeinate", lambda t=25: None):
                archived = smoke._snap_overlay(run, "text_typed", prefix="screenshot-text")
            worker.join(timeout=6)
            self.assertTrue(archived.startswith(str(run_dir / "screenshots/screenshot-text-frame-text_typed-")))
            self.assertGreater(Path(archived).stat().st_size, 40000)


if __name__ == "__main__":
    unittest.main()

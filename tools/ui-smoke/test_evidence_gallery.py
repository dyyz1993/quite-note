"""build_evidence_gallery 的单元测试：纯函数 + 一个用临时目录拼出来的最小证据包。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_evidence_gallery.py' -v
"""
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


gallery = load_module("build_evidence_gallery", "build_evidence_gallery.py")

SUITE_INFO = {
    "clipboard": {"title": "剪贴板面板", "summary": "打开剪贴板历史；搜索 → 命中、详情可见",
                  "area": ["Sources/QuiteNote/Clipboard/"], "shots": {"after": "搜索后的剪贴板面板"}},
    "launcher": {"title": "应用启动器", "summary": "打开启动器；搜索 finder → 出现 Finder",
                 "area": ["Sources/QuiteNote/AppLauncher/"], "shots": {}},
    "screenshot-toolbar": {"title": "截图标注工具栏", "summary": "换工具后高亮不动、主栏变宽",
                           "area": ["Sources/QuiteNote/UI/ScreenshotV2/"],
                           "shots": {"stage2_widened": "换工具后主栏左移变宽"}},
    "devcore": {"title": "存储隔离", "summary": "隔离存储可用", "area": []},
}


def result(name, reason="", evidence=""):
    return {"name": name, "status": "PASS", "duration_ms": 10, "reason": reason, "evidence": evidence, "selector": ""}


class ShortLabelTests(unittest.TestCase):
    def test_strips_timestamp_and_names_stages(self):
        self.assertEqual(gallery.short_label("launch-1796263530.png"), "launch")
        self.assertEqual(gallery.short_label("settings-open-1796263543.png"), "settings · open")
        self.assertEqual(gallery.short_label("clipboard-before-1796263532.png"), "clipboard · before")
        self.assertEqual(gallery.short_label("screenshot-toolbar-frame-stage2_widened-1796263559.png"),
                         "screenshot-toolbar · stage2_widened")
        self.assertEqual(gallery.short_label("screenshot-text-frame-text_typed-1796263559.png"),
                         "screenshot-text · typed")
        # 没有时间戳的文件名原样返回
        self.assertEqual(gallery.short_label("cleanup.png"), "cleanup")
        self.assertEqual(gallery.short_label("flash-notes-sidebar-hover-screenshot-1796283559.png"),
                         "flash-notes · 悬停说明 screenshot")
        self.assertEqual(gallery.short_label("flash-notes-sidebar-hover-rest-1796283559.png"),
                         "flash-notes · 悬停说明 基准帧")


class ShotKindTests(unittest.TestCase):
    def test_kind_is_the_tail_after_suite_prefix_and_timestamp(self):
        self.assertEqual(gallery.shot_kind("launch-1796263530.png", "launch"), "after")
        self.assertEqual(gallery.shot_kind("settings-open-1796263543.png", "settings"), "open")
        self.assertEqual(gallery.shot_kind("screenshot-toolbar-frame-stage2_widened-1796263559.png", "screenshot-toolbar"),
                         "stage2_widened")
        # 文件名前缀不是这个用例时整段当 kind，caption 会退到缺省说明
        self.assertEqual(gallery.shot_kind("other-1796263559.png", "launch"), "other")

    def test_caption_comes_from_suite_info_or_falls_back(self):
        self.assertEqual(gallery.caption_for("clipboard-1796263530.png", "clipboard", SUITE_INFO), "搜索后的剪贴板面板")
        self.assertEqual(gallery.caption_for("screenshot-toolbar-frame-stage2_widened-1796263559.png", "screenshot-toolbar", SUITE_INFO),
                         "换工具后主栏左移变宽")
        self.assertEqual(gallery.caption_for("screenshot-toolbar-frame-stage1_default-1796263553.png", "screenshot-toolbar", SUITE_INFO),
                         "该用例结束时的画面")
        self.assertEqual(gallery.caption_for("launcher-1796263595.png", "launcher", SUITE_INFO), "该用例结束时的画面")


class CollectScreenshotsTests(unittest.TestCase):
    def test_follows_report_order_and_dedups_across_cases(self):
        results = [
            result("launch", "main 520x640 (screenshots/launch-1.png)", "screenshots/launch-1.png"),
            result("toolbar", "frames=screenshot-toolbar-frame-stage1_default-2.png,screenshot-toolbar-frame-stage2_widened-3.png"),
            result("again", "screenshots/launch-1.png"),  # 已归第一个引用它的用例
            result("permissions", "", "recordings/ui-recording.mov"),  # 没有截图
        ]
        per_case = gallery.collect_screenshots(results)
        self.assertEqual([names for _, names in per_case], [
            ["launch-1.png"],
            ["screenshot-toolbar-frame-stage1_default-2.png", "screenshot-toolbar-frame-stage2_widened-3.png"],
            [],
            [],
        ])
        # 同一个用例里 reason 和 evidence 重复引用同一张只算一次
        self.assertEqual(gallery.collect_screenshots([result("x", "screenshots/a-1.png", "screenshots/a-1.png")])[0][1], ["a-1.png"])


class FocusSuitesTests(unittest.TestCase):
    def test_changed_area_selects_its_suite_and_splits_non_ui_paths(self):
        focus, other = gallery.focus_suites(
            ["Sources/QuiteNote/Clipboard/UI/ClipboardHistoryView.swift", ".github/workflows/ui-smoke.yml", "docs/x.md"],
            SUITE_INFO)
        self.assertEqual(focus, ["clipboard"])
        self.assertEqual(other, [".github/workflows/ui-smoke.yml", "docs/x.md"])

    def test_root_files_are_listed_by_name_not_as_dot_slash(self):
        self.assertEqual(gallery.summarize_paths(["CHANGELOG.md", "tools/ui-smoke/a.py", "tools/ui-smoke/b.py", "docs/x.md"]),
                         ["tools/ui-smoke/（2）", "CHANGELOG.md", "docs/（1）"])

    def test_build_script_change_is_not_a_focus_but_is_called_out(self):
        # run_ui_smoke.sh 把 build-app.sh 当全量；画廊里全是重点等于没有重点（2026-12-03 实锤 12 个重点徽章）
        focus, other = gallery.focus_suites(["build-app.sh", "tools/x.py"], SUITE_INFO)
        self.assertEqual((focus, other), ([], ["build-app.sh", "tools/x.py"]))
        self.assertTrue(gallery.touches_build(["build-app.sh"]))
        self.assertFalse(gallery.touches_build(["Sources/QuiteNote/Clipboard/a.swift"]))
        self.assertFalse(gallery.touches_build(None))
        page = gallery.render_html("t", {"run_id": "r"}, [(result("devcore"), [])], {}, "", "", SUITE_INFO, ["build-app.sh"])
        self.assertIn("改了 Package.swift / build-app.sh，本轮全量回归", page)
        self.assertIn("<details open><summary>基础回归", page)
        self.assertNotIn('badge focus', page)

    def test_no_change_means_no_focus(self):
        self.assertEqual(gallery.focus_suites([], SUITE_INFO), ([], []))

    def test_area_less_suites_are_never_focus(self):
        # devcore 没有 area：哪怕 build-app.sh 改了也不会被标成重点（它只是基础回归）
        self.assertNotIn("devcore", gallery.focus_suites(["Package.swift"], SUITE_INFO)[0])


class RenderHtmlTests(unittest.TestCase):
    def _page(self, changed=None):
        per_case = [(result("clipboard", "search → 3 rows; screenshots/clipboard-1796263530.png"), ["clipboard-1796263530.png"]),
                    (result("devcore"), [])]
        thumbs = {"clipboard-1796263530.png": (1440, 900, 1000, "shots/clipboard-1796263530.jpg")}
        manifest = {"run_id": "ui-x", "git_commit": "cbdd9115c2f0f647859d5d45805a1f814779c5d9", "git_describe": "cbdd911",
                    "started_at": "2026-12-03T02:05:22Z", "macos_version": "13.7.8", "suite_version": "1.5.0"}
        return gallery.render_html("标题", manifest, per_case, thumbs, "https://example.test/run", "", SUITE_INFO, changed)

    def test_pass_page_has_descriptions_links_and_commit(self):
        page = self._page()
        self.assertIn('<span class="badge">PASS</span>', page)
        self.assertIn('href="https://github.com/dyyz1993/quite-note/commit/cbdd9115c2f0f647859d5d45805a1f814779c5d9"', page)
        self.assertIn('href="https://example.test/run"', page)
        self.assertIn('<img src="shots/clipboard-1796263530.jpg"', page)
        # 截图带说明，用例带「检查了什么」和实测
        self.assertIn('<div class="what">搜索后的剪贴板面板</div>', page)
        self.assertIn("<b>检查了什么</b>：打开剪贴板历史；搜索 → 命中、详情可见", page)
        self.assertIn("实测：<code>search → 3 rows;", page)
        self.assertNotIn("完整证据包", page)  # 没给产物链接就不出现

    def test_focus_section_is_first_and_basics_are_collapsed(self):
        page = self._page(["Sources/QuiteNote/Clipboard/UI/ClipboardHistoryView.swift", "README.md"])
        self.assertIn("重点看：剪贴板面板", page)
        self.assertIn('<span class="badge focus">本轮重点</span>', page)
        self.assertIn("非界面改动（不涉及截图，1 个文件）", page)
        # 重点用例的段落出现在 <details> 之前，基础回归折叠
        self.assertLess(page.index("本轮重点"), page.index("<summary>基础回归"))
        self.assertNotIn("<details open><summary>基础回归", page)

    def test_without_focus_basics_are_open(self):
        page = self._page(["README.md"])
        self.assertIn("<details open><summary>基础回归", page)
        self.assertIn("没有界面用例受影响", page)

    def test_no_change_and_unknown_change_wordings(self):
        self.assertIn("没有文件改动", self._page([]))
        self.assertIn("未提供改动清单", self._page(None))

    def test_failed_case_marks_the_page_fail(self):
        failed = result("clipboard")
        failed["status"] = "FAIL"
        page = gallery.render_html("t", {"run_id": "r"}, [(failed, [])], {}, "", "", SUITE_INFO, [])
        self.assertIn('<span class="badge fail">FAIL</span>', page)


class EndToEndTests(unittest.TestCase):
    def _write_run(self, temp):
        run_dir, out = Path(temp) / "run", Path(temp) / "site" / "ui-evidence"
        (run_dir / "screenshots").mkdir(parents=True)
        (run_dir / "manifest.json").write_text(json.dumps({
            "run_id": "ui-test", "git_commit": "ab" * 20, "git_describe": "ab",
            "started_at": "2026-12-03T00:00:00Z", "macos_version": "13.7.8", "suite_version": "1.5.0"}), encoding="utf-8")
        (run_dir / "report.json").write_text(json.dumps({
            "status": "PASS", "results": [result("clipboard", "3 rows; screenshots/clipboard-1796263530.png"), result("perm", "", "recordings/x.mov")]}),
            encoding="utf-8")
        Image.new("RGB", (2880, 1800), (10, 20, 30)).save(run_dir / "screenshots" / "clipboard-1796263530.png")
        info = Path(temp) / "operations.json"
        info.write_text(json.dumps({"suite_version": "1.5.0", "suite_info": SUITE_INFO}), encoding="utf-8")
        changed = Path(temp) / "changed.txt"
        changed.write_text("Sources/QuiteNote/Clipboard/UI/ClipboardHistoryView.swift\n", encoding="utf-8")
        return run_dir, out, info, changed

    def test_builds_index_thumbs_and_latest_from_a_minimal_run(self):
        with tempfile.TemporaryDirectory() as temp:
            run_dir, out, info, changed = self._write_run(temp)
            self.assertEqual(gallery.main(["--run-dir", str(run_dir), "--out", str(out), "--suite-info", str(info),
                                           "--changed-files", str(changed)]), 0)
            page = (out / "index.html").read_text(encoding="utf-8")
            self.assertIn("重点看：剪贴板面板", page)
            with Image.open(out / "shots" / "clipboard-1796263530.jpg") as thumb:
                self.assertEqual(thumb.size, (1440, 900))  # 缩到 1440 宽
                self.assertEqual(thumb.format, "JPEG")
            latest = json.loads((out / "latest.json").read_text(encoding="utf-8"))
            self.assertEqual((latest["run_id"], latest["status"], latest["screenshots"], latest["changed_files"]), ("ui-test", "PASS", 1, 1))

    def test_missing_manifest_fails_loudly(self):
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(gallery.main(["--run-dir", temp, "--out", str(Path(temp) / "out"), "--suite-info", str(Path(temp) / "x.json")]), 1)


if __name__ == "__main__":
    unittest.main()

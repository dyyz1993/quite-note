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


def result(name, reason="", evidence=""):
    return {"name": name, "status": "PASS", "duration_ms": 10, "reason": reason, "evidence": evidence, "selector": ""}


class ShortLabelTests(unittest.TestCase):
    def test_strips_timestamp_and_names_stages(self):
        self.assertEqual(gallery.short_label("launch-1796263530.png"), "launch")
        self.assertEqual(gallery.short_label("settings-open-1796263543.png"), "settings · open")
        self.assertEqual(gallery.short_label("clipboard-before-1796263532.png"), "clipboard · before")
        self.assertEqual(gallery.short_label("screenshot-toolbar-frame-stage2_widened-1796263559.png"),
                         "screenshot-toolbar · stage2_widened")
        # 没有时间戳的文件名原样返回
        self.assertEqual(gallery.short_label("cleanup.png"), "cleanup")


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


class RenderHtmlTests(unittest.TestCase):
    def test_pass_page_links_commit_and_run(self):
        per_case = [(result("launch", "screenshots/launch-1796263530.png"), ["launch-1796263530.png"])]
        thumbs = {"launch-1796263530.png": (1440, 900, 1000, "shots/launch-1796263530.jpg")}
        manifest = {"run_id": "ui-x", "git_commit": "cbdd9115c2f0f647859d5d45805a1f814779c5d9", "git_describe": "cbdd911",
                    "started_at": "2026-12-03T02:05:22Z", "macos_version": "13.7.8", "suite_version": "1.4.0"}
        page = gallery.render_html("标题", manifest, per_case, thumbs, "https://example.test/run", "")
        self.assertIn('<span class="badge">PASS</span>', page)
        self.assertIn('href="https://github.com/dyyz1993/quite-note/commit/cbdd9115c2f0f647859d5d45805a1f814779c5d9"', page)
        self.assertIn('href="https://example.test/run"', page)
        self.assertIn('<img src="shots/launch-1796263530.jpg"', page)
        self.assertIn("<figcaption>launch</figcaption>", page)
        self.assertNotIn("完整证据包", page)  # 没给产物链接就不出现

    def test_failed_case_marks_the_page_fail(self):
        failed = result("clipboard")
        failed["status"] = "FAIL"
        page = gallery.render_html("t", {"run_id": "r"}, [(failed, [])], {}, "", "")
        self.assertIn('<span class="badge fail">FAIL</span>', page)


class EndToEndTests(unittest.TestCase):
    def test_builds_index_thumbs_and_latest_from_a_minimal_run(self):
        with tempfile.TemporaryDirectory() as temp:
            run_dir, out = Path(temp) / "run", Path(temp) / "site" / "ui-evidence"
            (run_dir / "screenshots").mkdir(parents=True)
            (run_dir / "manifest.json").write_text(json.dumps({
                "run_id": "ui-test", "git_commit": "ab" * 20, "git_describe": "ab",
                "started_at": "2026-12-03T00:00:00Z", "macos_version": "13.7.8", "suite_version": "1.4.0"}), encoding="utf-8")
            (run_dir / "report.json").write_text(json.dumps({
                "status": "PASS", "results": [result("launch", "screenshots/launch-1.png"), result("perm", "", "recordings/x.mov")]}),
                encoding="utf-8")
            Image.new("RGB", (2880, 1800), (10, 20, 30)).save(run_dir / "screenshots" / "launch-1.png")

            self.assertEqual(gallery.main(["--run-dir", str(run_dir), "--out", str(out)]), 0)
            self.assertTrue((out / "index.html").is_file())
            with Image.open(out / "shots" / "launch-1.jpg") as thumb:
                self.assertEqual(thumb.size, (1440, 900))  # 缩到 1440 宽
                self.assertEqual(thumb.format, "JPEG")
            latest = json.loads((out / "latest.json").read_text(encoding="utf-8"))
            self.assertEqual((latest["run_id"], latest["status"], latest["screenshots"]), ("ui-test", "PASS", 1))

    def test_missing_manifest_fails_loudly(self):
        with tempfile.TemporaryDirectory() as temp:
            self.assertEqual(gallery.main(["--run-dir", temp, "--out", str(Path(temp) / "out")]), 1)


if __name__ == "__main__":
    unittest.main()

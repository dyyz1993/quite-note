#!/usr/bin/env python3
"""tools/validate_bundle_info_plist.py 的自测：合成 plist 写成文件造样本，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_bundle_info_plist.py' -v
"""
import importlib.util
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "validate_bundle_info_plist", Path(__file__).resolve().parent / "validate_bundle_info_plist.py")
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)


def good_info(bundle_id="com.quitenote.app"):
    return {
        "CFBundleIdentifier": bundle_id,
        "CFBundleExecutable": "QuiteNote",
        "LSUIElement": True,
        "CFBundleURLTypes": [{
            "CFBundleURLName": "com.quitenote.app.entry",
            "CFBundleTypeRole": "Viewer",
            "CFBundleURLSchemes": ["quitenote"],
        }],
        "SUFeedURL": "https://example.com/appcast.xml",
    }


class BundleInfoTest(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="qn-bundle-info-")
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def make_app(self, info, sparkle=True, name="Quite Note.app"):
        app = self.root / name
        (app / "Contents").mkdir(parents=True, exist_ok=True)
        if info is not None:
            with open(app / "Contents" / "Info.plist", "wb") as f:
                plistlib.dump(info, f)
        if sparkle:
            (app / v.SPARKLE_FRAMEWORK).mkdir(parents=True, exist_ok=True)
        return app

    # ---------- 好样本 ----------
    def test_direct_production_passes(self):
        self.assertEqual(v.validate(self.make_app(good_info()), "direct"), [])

    def test_direct_dev_variant_passes_only_with_allow_bundle_id(self):
        app = self.make_app(good_info("com.quitenote.app.dev"))
        self.assertEqual(v.validate(app, "direct", "com.quitenote.app.dev"), [])
        self.assertTrue(v.validate(app, "direct"), "不带 --allow-bundle-id 时开发变体应该红")

    def test_app_store_passes_without_sparkle(self):
        app = self.make_app(good_info(), sparkle=False)
        self.assertEqual(v.validate(app, "app-store"), [])

    def test_url_scheme_is_case_insensitive_and_order_free(self):
        info = good_info()
        info["CFBundleURLTypes"] = [
            {"CFBundleURLSchemes": ["other"]},
            {"CFBundleURLSchemes": ["QuiteNOTE"]},
        ]
        self.assertEqual(v.validate(self.make_app(info), "direct"), [])

    # ---------- 已知坏样本 ----------
    def test_missing_url_scheme_fails(self):
        info = good_info()
        del info["CFBundleURLTypes"]
        errors = v.validate(self.make_app(info), "direct")
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("quitenote", errors[0])

    def test_empty_or_wrong_scheme_fails(self):
        for types in ([], [{"CFBundleURLSchemes": ["quite-note"]}], [{"CFBundleURLSchemes": []}], "not-a-list"):
            with self.subTest(types=types):
                info = good_info()
                info["CFBundleURLTypes"] = types
                errors = v.validate(self.make_app(info, name=f"x{abs(hash(str(types))) % 1000}.app"), "direct")
                self.assertTrue(any("CFBundleURLTypes" in e for e in errors), (types, errors))

    def test_lsui_element_must_be_true(self):
        for value in (False, None, 0):
            with self.subTest(value=value):
                info = good_info()
                if value is None:
                    del info["LSUIElement"]
                else:
                    info["LSUIElement"] = value
                self.assertTrue(any("LSUIElement" in e for e in v.validate(self.make_app(info), "direct")))

    def test_wrong_bundle_id_fails(self):
        errors = v.validate(self.make_app(good_info("com.other.app")), "direct")
        self.assertTrue(any("CFBundleIdentifier" in e for e in errors), errors)
        # --allow-bundle-id 只放行指定的那个，不是放行一切
        errors = v.validate(self.make_app(good_info("com.other.app")), "direct", "com.quitenote.app.dev")
        self.assertTrue(any("CFBundleIdentifier" in e for e in errors), errors)

    def test_direct_without_sparkle_fails(self):
        errors = v.validate(self.make_app(good_info(), sparkle=False), "direct")
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("Sparkle", errors[0])

    def test_app_store_with_sparkle_fails(self):
        errors = v.validate(self.make_app(good_info()), "app-store")
        self.assertEqual(len(errors), 1, errors)
        self.assertIn("Sparkle", errors[0])

    def test_all_errors_are_reported_together(self):
        info = {"CFBundleIdentifier": "x", "LSUIElement": False}
        errors = v.validate(self.make_app(info, sparkle=False), "direct")
        self.assertEqual(len(errors), 4, errors)

    def test_missing_or_unreadable_plist_fails(self):
        self.assertTrue(v.validate(self.make_app(None), "direct"))
        app = self.make_app(None)
        (app / "Contents" / "Info.plist").write_bytes(b"not a plist")
        self.assertTrue(v.validate(app, "direct"))

    # ---------- 命令行 ----------
    def test_cli_exit_codes_and_output(self):
        script = str(Path(v.__file__))
        bad = self.make_app(None)
        (bad / "Contents").mkdir(parents=True, exist_ok=True)
        with open(bad / "Contents" / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleIdentifier": "com.quitenote.app", "LSUIElement": True}, f)
        r = subprocess.run([sys.executable, script, str(bad), "--edition", "direct"], capture_output=True, text=True)
        self.assertNotIn("Traceback", r.stderr, "坏 plist 要报成一条明确错误，不能带 traceback 崩")
        # 坏 XML 的 plist：也要干净地报错并以 1 退出（构建红证时实锤过：曾直接 traceback）
        (bad / "Contents" / "Info.plist").write_bytes(b"<plist><dict><key>a</key></array></plist>")
        r = subprocess.run([sys.executable, script, str(bad), "--edition", "direct"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertNotIn("Traceback", r.stderr)
        self.assertIn("读不了", r.stdout)
        (bad / "Contents" / "Info.plist").unlink()
        r = subprocess.run([sys.executable, script, str(bad), "--edition", "direct"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertNotIn("Traceback", r.stderr)
        with open(bad / "Contents" / "Info.plist", "wb") as f:
            plistlib.dump({"CFBundleIdentifier": "com.quitenote.app", "LSUIElement": True}, f)
        r = subprocess.run([sys.executable, script, str(bad), "--edition", "direct"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
        self.assertIn("quitenote", r.stdout)
        good = self.make_app(good_info(), name="Good.app")
        r = subprocess.run([sys.executable, script, str(good), "--edition", "direct"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        r = subprocess.run([sys.executable, script, str(good), "--edition", "nope"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2, "未知 --edition 应该被 argparse 拒绝")


if __name__ == "__main__":
    unittest.main()

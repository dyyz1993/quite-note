#!/usr/bin/env python3
"""tools/validate_bundle_info_plist.py 的自测：合成 plist 写成文件造样本，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_bundle_info_plist.py' -v
"""
import importlib.util
import json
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
        "NSServices": [good_service()],
    }


def good_service():
    return {
        "NSMessage": "saveSelectionToQuiteNote",
        "NSPortName": "AppDelegate",
        "NSSendTypes": ["NSStringPboardType", "public.utf8-plain-text"],
        "NSMenuItem": {"default": v.SERVICE_TITLE},
    }


def good_actions(overrides=None):
    """extract.actionsdata 的最小好样本：动作和默认短语都非空。"""
    # 形状照实物：actions 是「动作名 → 定义」的对象，autoShortcuts 是数组
    data = {
        "actions": {name: {"identifier": name, "title": "t"} for name in v.REQUIRED_ACTIONS},
        "autoShortcuts": [{"actionIdentifier": name, "phraseTemplates": [{"key": "存到 ${applicationName}"}]}
                          for name in v.REQUIRED_ACTIONS],
    }
    data.update(overrides or {})
    return data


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
        # 默认带一份好的 App Intents 元数据；坏样本用 write_actions / drop_actions 改
        (app / v.APP_INTENTS_DIR).mkdir(parents=True, exist_ok=True)
        (app / v.APP_INTENTS_ACTIONS).write_text(json.dumps(good_actions()), encoding="utf-8")
        return app

    @staticmethod
    def write_actions(app, data):
        """data 可以是 dict（写成 JSON）、str / bytes（原样写）。"""
        (app / v.APP_INTENTS_DIR).mkdir(parents=True, exist_ok=True)
        payload = json.dumps(data) if isinstance(data, dict) else data
        (app / v.APP_INTENTS_ACTIONS).write_bytes(payload.encode("utf-8") if isinstance(payload, str) else payload)
        return app

    @staticmethod
    def drop_actions(app):
        import shutil
        shutil.rmtree(app / v.APP_INTENTS_DIR)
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
        # 两版共有 + 按版本 + 包内元数据各报一条：bundle id、LSUIElement、URL scheme、NSServices、元数据
        info = {"CFBundleIdentifier": "x", "LSUIElement": False}
        app = self.make_app(info, sparkle=False)
        self.drop_actions(app)
        errors = v.validate(app, "direct")
        self.assertEqual(len(errors), 6, errors)

    # ---------- 服务菜单（已知坏样本） ----------
    def test_missing_services_fails(self):
        for services in (None, [], "not-a-list", [{"NSMenuItem": {"default": "别的名字"}}]):
            with self.subTest(services=services):
                info = good_info()
                if services is None:
                    del info["NSServices"]      # 整个键没有（被从 Info.plist 模板里拿掉）
                else:
                    info["NSServices"] = services
                errors = v.validate(self.make_app(info, name=f"s{abs(hash(str(services))) % 1000}.app"), "direct")
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("NSServices", errors[0])

    def test_service_without_message_port_or_with_file_types_fails(self):
        bad = [
            ({**good_service(), "NSMessage": ""}, "NSMessage"),                              # 接收方法是空的
            (("NSPortName",), "NSPortName"),                                                 # 整个键没有
            (("NSSendTypes",), "NSSendTypes"),                                               # 不声明收什么
            ({**good_service(), "NSSendTypes": ["public.plain-text", "public.file-url"]}, "NSSendTypes"),   # 收文件路径
        ]
        for index, (service, expect) in enumerate(bad):
            with self.subTest(service=service):
                info = good_info()
                if isinstance(service, dict):
                    entry = service
                else:
                    entry = good_service()
                    for key in service:
                        del entry[key]
                info["NSServices"] = [entry]
                app = self.make_app(info, name=f"svc{index}.app")
                errors = v.validate(app, "direct")
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("NSServices", errors[0])
                self.assertIn(expect, errors[0])

    def test_service_send_types_order_and_both_names_are_fine(self):
        for send_types in (["public.utf8-plain-text"], ["NSStringPboardType"], sorted(v.SERVICE_SEND_TYPES)[::-1]):
            info = good_info()
            info["NSServices"] = [{**good_service(), "NSSendTypes": send_types}]
            self.assertEqual(v.validate(self.make_app(info, name=f"ok{abs(hash(str(send_types))) % 1000}.app"), "direct"), [])

    # ---------- 快捷指令元数据（已知坏样本） ----------
    def test_missing_app_intents_metadata_fails_for_both_editions(self):
        for edition, sparkle in (("direct", True), ("app-store", False)):
            with self.subTest(edition=edition):
                app = self.drop_actions(self.make_app(good_info(), sparkle=sparkle, name=f"no-meta-{edition}.app"))
                errors = v.validate(app, edition)
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("extract.actionsdata", errors[0])

    def test_empty_actions_or_auto_shortcuts_fails(self):
        # 空壳元数据：文件在，但动作 / 默认短语是空的——快捷指令里照样查不到
        for index, data in enumerate((good_actions({"actions": []}), good_actions({"actions": None}),
                                      good_actions({"actions": []}),
                                      good_actions({"actions": {"SaveToQuiteNote": {}}}),        # 少了两个动作
                                      good_actions({"actions": ["SaveToQuiteNote"]}),             # 形状不对（数组）
                                      good_actions({"autoShortcuts": [{"actionIdentifier": "SaveToQuiteNote"}]}),
                                      good_actions({"autoShortcuts": []}), good_actions({"autoShortcuts": "x"}), {})):
            with self.subTest(data=data):
                app = self.write_actions(self.make_app(good_info(), name=f"m{index}.app"), data)
                errors = v.validate(app, "direct")
                self.assertGreaterEqual(len(errors), 1, errors)
                self.assertTrue(all("extract.actionsdata" in e for e in errors), errors)
                self.assertTrue(any("actions" in e or "autoShortcuts" in e for e in errors))

    def test_unreadable_actions_data_fails_without_traceback(self):
        for index, payload in enumerate((b"not json", b"{", b"[1, 2]", b"", b"\xff\xfe")):
            with self.subTest(payload=payload):
                app = self.make_app(good_info(), name=f"j{index}.app")
                (app / v.APP_INTENTS_ACTIONS).write_bytes(payload)
                r = subprocess.run([sys.executable, str(Path(v.__file__)), str(app), "--edition", "direct"],
                                   capture_output=True, text=True)
                self.assertEqual(r.returncode, 1, r.stdout + r.stderr)
                self.assertNotIn("Traceback", r.stderr)
                self.assertIn("extract.actionsdata", r.stdout)

    def test_three_actions_and_shortcuts_are_required(self):
        # 三个动作各有短语：少一个动作 / 少一条短语都要红（动作被删、@AppShortcutsBuilder 少包一条都会这样）
        names = set(v.REQUIRED_ACTIONS)
        self.assertEqual(names, {"SaveToQuiteNote", "SearchQuiteNote", "StartQuiteNoteScreenshot"})
        app = self.write_actions(self.make_app(good_info(), sparkle=False), good_actions())
        self.assertEqual(v.validate(app, "app-store"), [])
        for index, shortcut in enumerate(v.REQUIRED_ACTIONS):
            with self.subTest(missing=shortcut):
                data = good_actions()
                data["autoShortcuts"] = [s for s in data["autoShortcuts"] if s.get("actionIdentifier") != shortcut]
                app = self.write_actions(self.make_app(good_info(), name=f"sc{index}.app"), data)
                errors = v.validate(app, "direct")
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("autoShortcuts", errors[0])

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

#!/usr/bin/env python3
"""tools/validate_bundle_info_plist.py 的自测：合成 plist 写成文件造样本，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_bundle_info_plist.py' -v
"""
import importlib.util
import json
import plistlib
import re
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


# 动作文案的键（和 Sources/QuiteNote/QuickEntry/Intents/ 里的字面量、两份 Localizable.strings 一致）
TITLE_KEYS = {
    "SaveToQuiteNote": {"title": "quickentry.intent.title.save", "desc": "quickentry.intent.desc.save",
                        "params": ["quickentry.intent.param.text", "quickentry.intent.param.title", "quickentry.intent.param.url"],
                        "short": "quickentry.intent.shorttitle.save"},
    "SearchQuiteNote": {"title": "quickentry.intent.title.search", "desc": "quickentry.intent.desc.search",
                        "params": ["quickentry.intent.param.query"], "short": "quickentry.intent.shorttitle.search"},
    "StartQuiteNoteScreenshot": {"title": "quickentry.intent.title.screenshot", "desc": "quickentry.intent.desc.screenshot",
                                 "params": [], "short": "quickentry.intent.shorttitle.screenshot"},
}


def all_title_keys():
    keys = []
    for entry in TITLE_KEYS.values():
        keys += [entry["title"], entry["desc"], entry["short"]] + entry["params"]
    return keys


def good_actions(overrides=None):
    """extract.actionsdata 的最小好样本：动作和默认短语都非空，标题都是译文表里有的键。"""
    # 形状照实物：actions 是「动作名 → 定义」的对象，autoShortcuts 是数组；文案字段是「键 + alternatives」
    data = {
        "actions": {name: {"identifier": name,
                           "title": {"alternatives": [], "key": TITLE_KEYS[name]["title"]},
                           "descriptionMetadata": {"descriptionText": {"alternatives": [], "key": TITLE_KEYS[name]["desc"]},
                                                   "searchKeywords": []},
                           "parameters": [{"name": key.rsplit(".", 1)[-1],
                                           "title": {"alternatives": [], "key": key}} for key in TITLE_KEYS[name]["params"]]}
                       for name in v.REQUIRED_ACTIONS},
        "autoShortcuts": [{"actionIdentifier": name,
                           "phraseTemplates": [{"alternatives": [], "key": "存到 ${applicationName}"}],
                           "shortTitle": {"alternatives": [], "key": TITLE_KEYS[name]["short"]}}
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
        # 默认带一份好的 App Intents 元数据和两份译文表；坏样本用 write_actions / drop_actions / write_tables 改
        (app / v.APP_INTENTS_DIR).mkdir(parents=True, exist_ok=True)
        (app / v.APP_INTENTS_ACTIONS).write_text(json.dumps(good_actions()), encoding="utf-8")
        self.write_tables(app, {language: {key: f"{language}:{key}" for key in all_title_keys()}
                                for language in v.LOCALIZATION_LANGUAGES})
        return app

    @staticmethod
    def write_tables(app, tables, service_title="Save to Quite Note"):
        """tables: {语言: {键: 译文}}；写了哪些语言就只留哪些语言的表。
        service_title：en.lproj/InfoPlist.strings 里服务菜单项的英文译名；None = 这张表不放服务名（坏样本）。"""
        for language in v.LOCALIZATION_LANGUAGES:
            folder = app / "Contents" / "Resources" / f"{language}.lproj"
            if folder.exists():
                import shutil
                shutil.rmtree(folder)
        for language, entries in tables.items():
            folder = app / "Contents" / "Resources" / f"{language}.lproj"
            folder.mkdir(parents=True, exist_ok=True)
            with open(folder / "Localizable.strings", "wb") as f:
                plistlib.dump(entries, f)
        english = app / "Contents" / "Resources" / "en.lproj"
        english.mkdir(parents=True, exist_ok=True)
        # 包里本来就有这张表（权限说明文案）；服务名另算
        info_strings = {"NSMicrophoneUsageDescription": "x"}
        if service_title is not None:
            info_strings[v.SERVICE_TITLE] = service_title
        with open(english / "InfoPlist.strings", "wb") as f:
            plistlib.dump(info_strings, f)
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

    # ---------- 动作文案的键必须在两份译文表里（已知坏样本） ----------
    def test_title_keys_of_the_real_source_are_all_in_the_real_tables(self):
        # 两个清单各自对着仓库里的实物：源码里的键字面量、两份 Localizable.strings。少一个键 / 两种语言不一致都红
        repo = Path(v.__file__).resolve().parent.parent
        intent_dir = repo / "Sources" / "QuiteNote" / "QuickEntry" / "Intents"
        source = "".join(path.read_text(encoding="utf-8") for path in sorted(intent_dir.glob("*.swift")))
        keys_in_source = set(re.findall(r'"(quickentry\.intent\.(?:title|desc|param|shorttitle)\.[a-z]+)"', source))
        self.assertEqual(keys_in_source, set(all_title_keys()), "Intents/ 下的键字面量变了，TITLE_KEYS 要跟着改")
        self.assertEqual({key for key, _ in v.metadata_title_keys(good_actions())}, set(all_title_keys()))
        for language in v.LOCALIZATION_LANGUAGES:
            # 读表走被测的 strings_table_keys（.strings 要用 plutil 读，Python 3.14 的 plistlib 不认旧式语法）
            table = v.strings_table_keys(repo / "Sources" / "QuiteNote" / "Resources" / "Localization",
                                         language)
            self.assertIsNotNone(table, f"{language} 的 Localizable.strings 读不了")
            missing = [key for key in all_title_keys() if key not in table]
            self.assertEqual(missing, [], f"{language} 表里缺：{missing}")

    def test_title_key_missing_from_one_table_fails(self):
        # 已知坏样本：en 表里删掉一个键 → 英文系统下「快捷指令」显示的是键名
        app = self.make_app(good_info())
        self.assertEqual(v.validate(app, "direct"), [])
        for language in v.LOCALIZATION_LANGUAGES:
            with self.subTest(language=language):
                app = self.make_app(good_info(), name=f"nokey-{language}.app")
                folder = app / "Contents" / "Resources" / f"{language}.lproj" / "Localizable.strings"
                with open(folder, "rb") as f:
                    table = plistlib.load(f)
                del table["quickentry.intent.title.save"]
                with open(folder, "wb") as f:
                    plistlib.dump(table, f)
                errors = v.validate(app, "direct")
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("quickentry.intent.title.save", errors[0])
                self.assertIn(f"{language}.lproj", errors[0])

    def test_hardcoded_title_fails(self):
        # 已知坏样本（2026-12-05 评审前的实物）：标题写死中文，不是键 → 译文表里查不到
        data = good_actions()
        data["actions"]["SaveToQuiteNote"]["title"] = {"alternatives": [], "key": "存入闪记"}
        errors = v.validate(self.write_actions(self.make_app(good_info()), data), "direct")
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(all("存入闪记" in e for e in errors), errors)

    def test_missing_or_unreadable_strings_table_fails(self):
        app = self.make_app(good_info())
        import shutil
        shutil.rmtree(app / "Contents" / "Resources" / "en.lproj")
        errors = v.validate(app, "direct")
        # 整个 en.lproj 没了：动作文案和服务菜单名各报一条
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(any("en.lproj/Localizable.strings" in e for e in errors), errors)
        self.assertTrue(any("en.lproj/InfoPlist.strings" in e for e in errors), errors)
        app = self.make_app(good_info(), name="bad-strings.app")
        (app / "Contents" / "Resources" / "zh-Hans.lproj" / "Localizable.strings").write_bytes(b"not a strings file")
        errors = v.validate(app, "direct")
        self.assertEqual(len(errors), 1, errors)

    # ---------- 服务菜单项的名字（已知坏样本：放错表 / 没有英文译名） ----------
    def test_service_title_must_be_in_the_english_infoplist_strings(self):
        app = self.make_app(good_info())
        self.assertEqual(v.validate(app, "direct"), [])
        # 坏样本 1（2026-12-06 评审前的实物）：译名只写在 en 的 Localizable.strings 里，系统查不到
        for index, title in enumerate((None, v.SERVICE_TITLE, "", "   ")):
            with self.subTest(title=title):
                app = self.make_app(good_info(), name=f"svc{index}.app")
                self.write_tables(app, {language: {key: f"{language}:{key}" for key in all_title_keys()}
                                        for language in v.LOCALIZATION_LANGUAGES}, service_title=title)
                if title is None:
                    with open(app / "Contents" / "Resources" / "en.lproj" / "Localizable.strings", "ab") as f:
                        f.write(plistlib.dumps({v.SERVICE_TITLE: "Save to Quite Note"}))
                errors = v.validate(app, "direct")
                self.assertEqual(len(errors), 1, errors)
                self.assertIn("en.lproj/InfoPlist.strings", errors[0])
                self.assertIn(v.SERVICE_TITLE, errors[0])

    def test_real_tables_carry_the_service_title_in_the_right_table(self):
        # 对着仓库实物：英文译名在 en 的 InfoPlist.strings 里，且不在 Localizable.strings 里（放错了表系统不认）
        repo = Path(v.__file__).resolve().parent.parent
        localization = repo / "Sources" / "QuiteNote" / "Resources" / "Localization"
        english = v.strings_table_entries(localization, "en", "InfoPlist")
        self.assertIsNotNone(english, "仓库里读不到 en.lproj/InfoPlist.strings")
        self.assertEqual(english.get(v.SERVICE_TITLE), "Save to Quite Note")
        for language in v.LOCALIZATION_LANGUAGES:
            self.assertNotIn(v.SERVICE_TITLE, v.strings_table_keys(localization, language),
                              f"{language} 的 Localizable.strings 里不该再有服务名（系统不查这张表）")

    # ---------- 商店版风味的最小包必须过同一份校验 ----------
    def store_flavor_info(self):
        """把 ci_app_store_flavor.sh 里那段 Python 原样跑一遍，返回它写出来的 Info.plist。"""
        repo = Path(v.__file__).resolve().parent.parent
        script = (repo / "tools" / "ci_app_store_flavor.sh").read_text(encoding="utf-8")
        block = re.search(r"<<'PY'\n(.*?)\nPY\n", script, re.S).group(1)
        app = self.root / "flavor.app"
        (app / "Contents").mkdir(parents=True, exist_ok=True)
        subprocess.run([sys.executable, "-", str(app)], input=block, text=True, check=True)
        with open(app / "Contents" / "Info.plist", "rb") as f:
            return plistlib.load(f)

    def test_store_flavor_stub_passes_the_shared_checks(self):
        # 已知坏样本（2026-12-06）：产物校验加了 NSServices，商店版风味用的这份最小 Info.plist 没跟上，
        # PR CI 里的商店版风味 job 当场红。这里不许两处再各走各的
        # 照脚本的做法：最小 Info.plist + 仓库里真实的译文表 + 一份好的元数据，走完整的产物校验
        import shutil
        repo = Path(v.__file__).resolve().parent.parent
        self.store_flavor_info()
        app = self.root / "flavor.app"
        for folder in (repo / "Sources" / "QuiteNote" / "Resources" / "Localization").glob("*.lproj"):
            shutil.copytree(folder, app / "Contents" / "Resources" / folder.name)
        self.write_actions(app, good_actions())
        self.assertEqual(v.validate(app, "app-store"), [], "商店版风味的最小包过不了产物校验——PR CI 里那个 job 会红")

    def test_services_declaration_is_the_same_in_both_scripts(self):
        # build-app.sh 的模板和风味脚本的最小 plist 里的 NSServices 必须一字不差
        repo = Path(v.__file__).resolve().parent.parent
        build = (repo / "build-app.sh").read_text(encoding="utf-8")
        start = build.index("<key>NSServices</key>")
        end = build.index("<key>NSSupportsAutomaticGraphicsSwitching</key>", start)
        template = plistlib.loads("<plist><dict>" + build[start:end].strip() + "</dict></plist>")["NSServices"]
        self.assertEqual(self.store_flavor_info()["NSServices"], template)

    def test_parameter_and_shortcut_and_description_keys_are_checked(self):
        # 三处各有坏样本：参数标题、shortTitle、描述
        for index, mutate in enumerate((
                lambda data: data["actions"]["SaveToQuiteNote"]["parameters"][0]["title"].update(key="quickentry.nope.param"),
                lambda data: data["autoShortcuts"][1]["shortTitle"].update(key="quickentry.nope.short"),
                lambda data: data["actions"]["SearchQuiteNote"]["descriptionMetadata"]["descriptionText"].update(key="quickentry.nope.desc"))):
            with self.subTest(index=index):
                data = good_actions()
                mutate(data)
                errors = v.validate(self.write_actions(self.make_app(good_info(), name=f"k{index}.app"), data), "direct")
                self.assertEqual(len(errors), 2, errors)
                self.assertTrue(all("quickentry.nope" in e for e in errors), errors)

    def test_phrases_are_not_looked_up_in_the_tables(self):
        # 默认短语是字面量（含 ${applicationName}），不在译文表里，也不该被要求
        app = self.make_app(good_info())
        data = good_actions()
        data["autoShortcuts"][0]["phraseTemplates"].append({"alternatives": [], "key": "存到 ${applicationName}"})
        self.assertEqual(v.validate(self.write_actions(app, data), "direct"), [])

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

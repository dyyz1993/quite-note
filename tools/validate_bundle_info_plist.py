#!/usr/bin/env python3
"""双版本护栏 #4：两种构建共有的入口声明不能被构建模式吃掉。

对打好的 .app 读 `Contents/Info.plist`，断言两版都必须有的键，以及按版本（--edition）的附加断言；
再看包里的「快捷指令」元数据（`Contents/Resources/Metadata.appintents/`，2026-12-05 第二批起）。
接在 build-app.sh 的打包末尾：失败即构建失败，产不出「没登记 URL scheme 的坏包」。

    python3 tools/validate_bundle_info_plist.py <xxx.app> --edition direct|app-store
                                               [--allow-bundle-id com.quitenote.app.dev]

断言（按 build-app.sh 的实际行为写，2026-12-05 核对）：
  两版都必须：
    - CFBundleURLTypes 里有一个条目的 CFBundleURLSchemes 含 `quitenote`（快捷入口，两版共有）
    - LSUIElement 为真（菜单栏应用）
    - NSServices 里有「存入 Quite Note」（NSMessage / NSPortName / NSMenuItem default / 只收纯文本的 NSSendTypes）
    - Contents/Resources/Metadata.appintents/extract.actionsdata 在、是合法 JSON，且 actions 与 autoShortcuts
      都非空——SwiftPM 不会自动产出它，build-app.sh 靠 tools/build_app_intents_metadata.sh 生成；
      「空壳元数据」是已知坏样本：文件在但动作列表是空的，快捷指令里照样查不到
    - 元数据里每个标题键（动作标题 / 描述 / 参数标题 / shortTitle）在 en 和 zh-Hans 两份 Localizable.strings
      里都查得到——这些文字是 `LocalizedStringResource` 的键字面量，从源码抽成静态元数据；键不在表里，
      「快捷指令」里显示的就是键名（或写死的那一种语言）。默认短语（phrases）是字面量，不查
    - CFBundleIdentifier == com.quitenote.app（两版同一个 bundle ID；--allow-bundle-id 放行开发变体）
  direct（官网版）：Contents/Frameworks/Sparkle.framework 必须在（build-app.sh 找不到 Sparkle 本身就硬失败）
  app-store（商店版）：Contents/Frameworks/Sparkle.framework 必须不在（build-app.sh --app-store 会删）
  不断言的：SUFeedURL / SUPublicEDKey——现状两种构建的 heredoc 都无条件写入（含商店版），
    是否该从商店版拿掉是另一个决定，这里不凭想象断言。版本相关的新断言加在 EDITION_RULES。

自测：tools/test_validate_bundle_info_plist.py（合成 plist + 已知坏样本）。
"""
import argparse
import json
import plistlib
import plistlib
import subprocess
import sys
import xml.parsers.expat
from pathlib import Path

URL_SCHEME = "quitenote"
SERVICE_TITLE = "存入 Quite Note"           # Info.plist NSServices → NSMenuItem default（zh-Hans）
SERVICE_SEND_TYPES = {"NSStringPboardType", "public.utf8-plain-text"}   # 只收纯文本
APP_INTENTS_DIR = "Contents/Resources/Metadata.appintents"
APP_INTENTS_ACTIONS = APP_INTENTS_DIR + "/extract.actionsdata"
# 必须在元数据里的动作（Sources/QuiteNote/QuickEntry/Intents/QuickEntryIntents.swift）
REQUIRED_ACTIONS = ("SaveToQuiteNote", "SearchQuiteNote", "StartQuiteNoteScreenshot")
PRODUCTION_BUNDLE_ID = "com.quitenote.app"
SPARKLE_FRAMEWORK = "Contents/Frameworks/Sparkle.framework"
# 动作文案的译文表：build-app.sh 把 Sources/QuiteNote/Resources/Localization/<lang>.lproj 拷进包的 Resources
LOCALIZATION_LANGUAGES = ("en", "zh-Hans")


def _title_key(field):
    """元数据里的一个文案字段（`{"key": …, "alternatives": […]}`）→ 键；形状不对返回 None。"""
    if isinstance(field, dict) and isinstance(field.get("key"), str):
        return field["key"]
    return None


def metadata_title_keys(data):
    """extract.actionsdata 里所有要在译文表里查得到的键：[(键, 出现在哪)]。"""
    found = []
    for name, action in (data.get("actions") or {}).items() if isinstance(data.get("actions"), dict) else []:
        if not isinstance(action, dict):
            continue
        found.append((_title_key(action.get("title")), f"动作 {name} 的标题"))
        description = action.get("descriptionMetadata")
        found.append((_title_key(description.get("descriptionText") if isinstance(description, dict) else None),
                      f"动作 {name} 的描述"))
        for parameter in action.get("parameters") or []:
            if isinstance(parameter, dict):
                found.append((_title_key(parameter.get("title")), f"动作 {name} 的参数 {parameter.get('name')} 的标题"))
    for shortcut in data.get("autoShortcuts") or []:
        if isinstance(shortcut, dict):
            found.append((_title_key(shortcut.get("shortTitle")),
                          f"默认短语条目 {shortcut.get('actionIdentifier')} 的 shortTitle"))
    return found


def strings_table_entries(resources: Path, language, name="Localizable"):
    """resources/<language>.lproj/<name>.strings 的全部键值（resources 可以是包的 Contents/Resources，
    也可以是仓库的 Sources/QuiteNote/Resources/Localization）；表不在 / 读不了返回 None。"""
    table = resources / f"{language}.lproj" / f"{name}.strings"
    if not table.is_file():
        return None
    with open(table, "rb") as f:
        raw = f.read()
    try:
        entries = plistlib.loads(raw)
    except (plistlib.InvalidFileException, ValueError, xml.parsers.expat.ExpatError):
        # .strings 是旧式语法：Python 3.14 的 plistlib 根本不认（仓库里这两份表它读不了，plutil -lint 是过的），
        # 所以用 plutil 转 JSON——它才是系统读这份表用的解析器
        try:
            done = subprocess.run(["plutil", "-convert", "json", "-o", "-", str(table)],
                                  capture_output=True, text=True, timeout=30)
            entries = json.loads(done.stdout) if done.returncode == 0 else None
        except (OSError, ValueError, subprocess.SubprocessError):
            return None
    return entries if isinstance(entries, dict) else None


def strings_table_keys(resources: Path, language):
    """Localizable.strings 的全部键（只要键的调用方用这个）。"""
    entries = strings_table_entries(resources, language)
    return set(entries) if entries is not None else None


def service_title_errors(app: Path):
    """服务菜单项的名字在英文系统下要被本地化：系统拿 NSMenuItem default 的原文当键，去包里的
    <语言>.lproj/InfoPlist.strings 查译文（不是 Localizable.strings——2026-12-06 评审前的实物就放错了表）。"""
    entries = strings_table_entries(app / "Contents" / "Resources", "en", "InfoPlist")
    if entries is None:
        return [f"包里读不到 en.lproj/InfoPlist.strings——英文系统下「{SERVICE_TITLE}」这个服务菜单项只能显示中文"]
    value = entries.get(SERVICE_TITLE)
    if not isinstance(value, str) or not value.strip() or value == SERVICE_TITLE:
        return [f"en.lproj/InfoPlist.strings 里「{SERVICE_TITLE}」没有英文译名（现在是 {value!r}）"
                "——英文系统下服务菜单项会显示中文"]
    return []


def localization_errors(app: Path):
    """元数据里的标题键必须在两种语言的译文表里都有。"""
    path = app / APP_INTENTS_ACTIONS
    if not path.is_file():
        return []    # 文件不在 / 读不了 / 形状不对由 app_intents_errors 报，这里不重复
    try:
        data = json.loads(path.read_bytes())
    except (ValueError, UnicodeDecodeError):
        return []
    if not isinstance(data, dict):
        return []
    errors = []
    resources = app / "Contents" / "Resources"
    for language in LOCALIZATION_LANGUAGES:
        keys = strings_table_keys(resources, language)
        if keys is None:
            errors.append(f"包里读不到 {language}.lproj/Localizable.strings——「快捷指令」里的动作文案查不到译文")
    if errors:
        return errors
    for key, where in metadata_title_keys(data):
        if key is None:
            errors.append(f"{APP_INTENTS_ACTIONS} 里{where}不是「键 + alternatives」的形状")
            continue
        for language in LOCALIZATION_LANGUAGES:
            if key not in strings_table_keys(resources, language):
                errors.append(f"{APP_INTENTS_ACTIONS} 里{where}的键 {key!r} 在 {language}.lproj 的 Localizable.strings 里查不到"
                              "（「快捷指令」里会显示键名）")
    return errors


def _is_true(value):
    return value is True or value == 1 or value == "1" or value == "YES"


def has_url_scheme(info, scheme=URL_SCHEME):
    for entry in info.get("CFBundleURLTypes", []) or []:
        if not isinstance(entry, dict):
            continue
        schemes = entry.get("CFBundleURLSchemes", []) or []
        if isinstance(schemes, str):
            schemes = [schemes]
        if any(isinstance(s, str) and s.lower() == scheme.lower() for s in schemes):
            return True
    return False


def service_errors(info):
    """系统「服务」菜单的登记：Info.plist NSServices。"""
    errors = []
    services = info.get("NSServices")
    if not isinstance(services, list) or not services:
        return ["NSServices 不存在或是空的——系统「服务」菜单里不会有「存入 Quite Note」"]
    match = None
    for entry in services:
        menu = entry.get("NSMenuItem") if isinstance(entry, dict) else None
        if isinstance(menu, dict) and SERVICE_TITLE in (menu.get("default"),):
            match = entry
            break
    if match is None:
        return [f"NSServices 里没有菜单名为「{SERVICE_TITLE}」的服务（只有 {[e.get('NSMenuItem') for e in services if isinstance(e, dict)]}）"]
    for key in ("NSMessage", "NSPortName"):
        if not isinstance(match.get(key), str) or not match[key]:
            errors.append(f"NSServices「{SERVICE_TITLE}」缺 {key}（系统找不到接收方法 / 端口）")
    send_types = set(match.get("NSSendTypes") or [])
    if not send_types or not send_types <= SERVICE_SEND_TYPES:
        errors.append(f"NSServices「{SERVICE_TITLE}」的 NSSendTypes 是 {sorted(send_types)}：只收纯文本 {sorted(SERVICE_SEND_TYPES)}"
                      "（文件路径类型在商店版沙盒里拿不到，两版一致）")
    return errors


def app_intents_errors(app: Path):
    """「快捷指令」动作的元数据：目录在、文件在、能解析、动作和默认短语都非空。"""
    path = app / APP_INTENTS_ACTIONS
    if not path.is_file():
        return [f"缺少 {APP_INTENTS_ACTIONS}——「快捷指令」查不到 Quite Note 的动作"
                "（build-app.sh 的 tools/build_app_intents_metadata.sh 那一步没跑或被拿掉了）"]
    try:
        data = json.loads(path.read_bytes())
    except (ValueError, UnicodeDecodeError) as e:
        return [f"{APP_INTENTS_ACTIONS} 不是合法 JSON：{type(e).__name__}: {e}"]
    if not isinstance(data, dict):
        return [f"{APP_INTENTS_ACTIONS} 顶层不是 JSON 对象（实际 {type(data).__name__}）"]
    # 实物（2026-12-05 用 Xcode 27.2 的 appintentsmetadataprocessor 产出核对）：actions 是「动作名 → 定义」
    # 的对象，autoShortcuts 是数组
    errors = []
    actions = data.get("actions")
    if not isinstance(actions, dict) or not actions:
        errors.append(f"{APP_INTENTS_ACTIONS} 的 actions 是空的——空壳元数据，快捷指令里查不到动作")
    for name in REQUIRED_ACTIONS:
        if not (isinstance(actions, dict) and name in actions):
            errors.append(f"{APP_INTENTS_ACTIONS} 的 actions 里没有 {name}")
    shortcuts = data.get("autoShortcuts")
    if not isinstance(shortcuts, list) or not shortcuts:
        errors.append(f"{APP_INTENTS_ACTIONS} 的 autoShortcuts 是空的——AppShortcutsProvider 的短语没被抽出来"
                      "（@AppShortcutsBuilder 不能省）")
        return errors
    with_phrases = {s.get("actionIdentifier") for s in shortcuts if isinstance(s, dict)}
    for name in REQUIRED_ACTIONS:
        if name not in with_phrases:
            errors.append(f"{APP_INTENTS_ACTIONS} 的 autoShortcuts 里没有 {name} 的默认短语"
                          "（AppShortcutsProvider 里少写了一条 AppShortcut）")
    return errors


def common_errors(info, allowed_bundle_id=None):
    """两版都必须满足的断言。返回错误列表（空 = 通过）。"""
    errors = []
    errors += service_errors(info)
    if not has_url_scheme(info):
        errors.append(f"CFBundleURLTypes 里没有 scheme `{URL_SCHEME}`——两版共有的快捷入口被构建吃掉了")
    if not _is_true(info.get("LSUIElement")):
        errors.append("LSUIElement 不为真（菜单栏应用启动时会抢 Dock 和前台）")
    bid = info.get("CFBundleIdentifier")
    expected = allowed_bundle_id or PRODUCTION_BUNDLE_ID
    if bid != expected:
        errors.append(f"CFBundleIdentifier 是 {bid!r}，应为 {expected!r}（两版同一个 bundle ID）")
    return errors


def direct_errors(app: Path, info):
    """官网版附加断言。"""
    errors = []
    if not (app / SPARKLE_FRAMEWORK).is_dir():
        errors.append(f"官网版缺少 {SPARKLE_FRAMEWORK}（Sparkle 在线更新不可用）")
    return errors


def app_store_errors(app: Path, info):
    """商店版附加断言。"""
    errors = []
    if (app / SPARKLE_FRAMEWORK).exists():
        errors.append(f"商店版不得带 {SPARKLE_FRAMEWORK}（嵌套可执行文件没有描述文件，ASC 会拒）")
    return errors


# 版本相关的断言留在这里；新增一条先确认 build-app.sh 的真实行为，再写
EDITION_RULES = {
    "direct": direct_errors,
    "app-store": app_store_errors,
}


def validate(app: Path, edition, allowed_bundle_id=None):
    """返回错误列表（空 = 通过）。"""
    errors = []
    plist = app / "Contents" / "Info.plist"
    try:
        with open(plist, "rb") as f:
            info = plistlib.load(f)
    except (OSError, ValueError, xml.parsers.expat.ExpatError) as e:
        # plistlib.InvalidFileException 是 ValueError 的子类；坏 XML 抛的 ExpatError 不是，要单独列
        return [f"读不了 {plist}（plist 坏了或不存在）：{type(e).__name__}: {e}"]
    if not isinstance(info, dict):
        return [f"{plist} 顶层不是字典"]
    errors += common_errors(info, allowed_bundle_id)
    errors += app_intents_errors(app)
    errors += localization_errors(app)
    errors += service_title_errors(app)
    errors += EDITION_RULES[edition](app, info)
    return errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("app", type=Path, help=".app 路径")
    parser.add_argument("--edition", required=True, choices=sorted(EDITION_RULES))
    parser.add_argument("--allow-bundle-id", help="放行的 bundle ID（开发变体 com.quitenote.app.dev）")
    args = parser.parse_args(argv)
    errors = validate(args.app, args.edition, args.allow_bundle_id)
    if errors:
        print(f"✗ 产物校验失败（{args.edition}）：{args.app}")
        for e in errors:
            print(f"  - {e}")
        return 1
    print(f"✓ 产物校验通过（{args.edition}）：{args.app}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""双版本护栏 #4：两种构建共有的入口声明不能被构建模式吃掉。

对打好的 .app 读 `Contents/Info.plist`，断言两版都必须有的键，以及按版本（--edition）的附加断言。
接在 build-app.sh 的打包末尾：失败即构建失败，产不出「没登记 URL scheme 的坏包」。

    python3 tools/validate_bundle_info_plist.py <xxx.app> --edition direct|app-store
                                               [--allow-bundle-id com.quitenote.app.dev]

断言（按 build-app.sh 的实际行为写，2026-12-05 核对）：
  两版都必须：
    - CFBundleURLTypes 里有一个条目的 CFBundleURLSchemes 含 `quitenote`（快捷入口，两版共有）
    - LSUIElement 为真（菜单栏应用）
    - CFBundleIdentifier == com.quitenote.app（两版同一个 bundle ID；--allow-bundle-id 放行开发变体）
  direct（官网版）：Contents/Frameworks/Sparkle.framework 必须在（build-app.sh 找不到 Sparkle 本身就硬失败）
  app-store（商店版）：Contents/Frameworks/Sparkle.framework 必须不在（build-app.sh --app-store 会删）
  不断言的：SUFeedURL / SUPublicEDKey——现状两种构建的 heredoc 都无条件写入（含商店版），
    是否该从商店版拿掉是另一个决定，这里不凭想象断言。版本相关的新断言加在 EDITION_RULES。

自测：tools/test_validate_bundle_info_plist.py（合成 plist + 已知坏样本）。
"""
import argparse
import plistlib
import xml.parsers.expat
import sys
from pathlib import Path

URL_SCHEME = "quitenote"
PRODUCTION_BUNDLE_ID = "com.quitenote.app"
SPARKLE_FRAMEWORK = "Contents/Frameworks/Sparkle.framework"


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


def common_errors(info, allowed_bundle_id=None):
    """两版都必须满足的断言。返回错误列表（空 = 通过）。"""
    errors = []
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

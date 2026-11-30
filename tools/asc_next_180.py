# -*- coding: utf-8 -*-
"""ASC 后续：1.8.0 版本记录已建（id 见 /tmp/qn-asc-180-version-id）。
本脚本：① 本地化（zh-CN）+ What's New；② 上传完成后关联构建（build id 由 --build-id 传入）。"""
import importlib.util as ilu
import json
import pathlib
import sys

spec = ilu.spec_from_file_location("asc_api", "/Users/xuyingzhou/Project/study-mac-app/quite-note/tools/asc-api.py")
m = ilu.module_from_spec(spec)
spec.loader.exec_module(m)
asc = m.asc

APP_ID = "6802559186"
VID = pathlib.Path("/tmp/qn-asc-180-version-id").read_text().strip() if pathlib.Path("/tmp/qn-asc-180-version-id").exists() else ""
WHATS_NEW = ("更新下载有进度了：点主面板右上角的更新按钮，下载期间外圈显示进度环、中间显示百分比。"
             "另修复剪贴板历史的若干可靠性问题。")
mode = sys.argv[1] if len(sys.argv) > 1 else "localize"


def step(title, out):
    if "httpError" in out:
        print("FAILED:", json.dumps(out, ensure_ascii=False)[:500])
        sys.exit(1)
    print(f"== {title} == ok")
    return out


if not VID:
    print("缺版本 id（/tmp/qn-asc-180-version-id）")
    sys.exit(1)

if mode == "localize":
    loc = asc("GET", f"/v1/appStoreVersions/{VID}/appStoreVersionLocalizations?limit=10")
    if loc.get("data"):
        loc_id = loc["data"][0]["id"]
        locale = loc["data"][0]["attributes"].get("locale")
        print("已有本地化", locale, "id=", loc_id)
        out = asc("PATCH", f"/v1/appStoreVersionLocalizations/{loc_id}", {
            "data": {"type": "appStoreVersionLocalizations", "id": loc_id,
                     "attributes": {"whatsNew": WHATS_NEW}}})
        step(f"写 What's New（{locale}）", out)
    else:
        out = asc("POST", "/v1/appStoreVersionLocalizations", {
            "data": {"type": "appStoreVersionLocalizations",
                     "attributes": {"locale": "zh-CN", "whatsNew": WHATS_NEW,
                                    "description": " QuiteNote：本地优先的剪贴板 / 截图 / 录屏效率工具",
                                    "keywords": "剪贴板,截图,录屏,便签,菜单栏",
                                    "promotionalText": "", "supportUrl": "https://quitenote-privacy.pages.dev/"},
                     "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": VID}}}}})
        step("创建 zh-CN 本地化 + What's New", out)

elif mode == "attach-build":
    build_id = sys.argv[2]
    out = asc("PATCH", f"/v1/appStoreVersions/{VID}", {
        "data": {"type": "appStoreVersions", "id": VID,
                 "relationships": {"build": {"data": {"type": "builds", "id": build_id}}}}})
    step(f"把 build {build_id} 关联到 1.8.0 版本", out)

elif mode == "status":
    out = asc("GET", f"/v1/appStoreVersions/{VID}?fields[appStoreVersions]=versionString,appStoreState,uploadedDate")
    a = out.get("data", {}).get("attributes", {})
    print(a.get("versionString"), "|", a.get("appStoreState"), "| uploaded:", a.get("uploadedDate"))

else:
    print("用法：asc_next_180.py localize | attach-build <buildId> | status")

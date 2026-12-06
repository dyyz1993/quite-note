#!/usr/bin/env python3
"""合并/创建 Sparkle appcast.xml（CI 发版时调用）。

用法: make_appcast.py <version> <dmg_url> <dmg_size> <ed_signature> <pub_date> [release_notes_file]
可选第 6 参：发版说明文件（CHANGELOG 对应段落的原文）。给了就嵌进 item 的
<description>（CDATA）→ Sparkle 更新弹窗直接纯文本显示，不用开网页；
不给则维持旧行为（item 携带 releaseNotesLink，弹窗里加载 GitHub Release 页）
在 gh-pages 工作目录内运行；有 appcast.xml 则替换同版本 item 后插入新 item，
无则创建骨架文件。"""
import sys
import os
import re


def build_item(version: str, dmg_url: str, dmg_size: str, sig: str, pub_date: str,
               notes_file: str | None = None) -> str:
    # Sparkle 更新弹窗优先显示 item 的 <description>（CDATA 纯文本）；没有它才去
    # 加载 releaseNotesLink（网页视图，慢且要开 GitHub）。releaseNotesLink 保留：
    # 旧版校验脚本和「了解详情」兜底都还用得上。
    description = ""
    if notes_file:
        notes = open(notes_file, encoding="utf-8").read().strip()
        if notes:
            description = ("        <description><![CDATA[\n"
                           + notes.replace("]]>", "] ]>")
                           + "\n]]></description>\n")
    return (
        "    <item>\n"
        f"        <title>Version {version}</title>\n"
        + description +
        f"        <pubDate>{pub_date}</pubDate>\n"
        f"        <pubDate>{pub_date}</pubDate>\n"
        f"        <sparkle:version>{version}</sparkle:version>\n"
        f"        <sparkle:shortVersionString>{version}</sparkle:shortVersionString>\n"
        "        <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>\n"
        f"        <sparkle:releaseNotesLink>https://github.com/dyyz1993/quite-note/releases/tag/v{version}</sparkle:releaseNotesLink>\n"
        f'        <enclosure url="{dmg_url}" length="{dmg_size}" '
        f'type="application/x-bzip2" sparkle:edSignature="{sig}"/>\n'
        "    </item>\n"
    )


def main() -> None:
    args = sys.argv[1:7]
    version, dmg_url, dmg_size, sig, pub_date = args[:5]
    notes_file = args[5] if len(args) > 5 else None
    path = "appcast.xml"
    item = build_item(version, dmg_url, dmg_size, sig, pub_date, notes_file)

    if os.path.exists(path):
        content = open(path).read()
        # 移除同版本旧 item（重发同 tag 时替换而不是重复）
        content = re.sub(
            r"    <item>\n(?:(?!    </item>).)*?"
            rf"<sparkle:version>{re.escape(version)}</sparkle:version>.*?    </item>\n",
            "",
            content,
            flags=re.S,
        )
        content = content.replace("</channel>", item + "</channel>")
    else:
        content = (
            '<?xml version="1.0" standalone="yes"?>\n'
            '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">\n'
            "    <channel>\n"
            "        <title>QuiteNote</title>\n"
            "        <link>https://dyyz1993.github.io/quite-note/appcast.xml</link>\n"
            "        <description>QuiteNote 更新清单</description>\n"
            "        <language>zh-cn</language>\n"
            + item
            + "    </channel>\n</rss>\n"
        )
    open(path, "w").write(content)
    print(f"appcast 已更新：版本 {version}")


if __name__ == "__main__":
    main()

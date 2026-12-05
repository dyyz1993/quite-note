#!/usr/bin/env python3
"""双版本护栏 #1：`#if APP_STORE` 只许出现在白名单文件里。

规矩（设计稿 `docs/plans/2026-12-05-quick-entry-and-plugin-editions-design.md` 第 5 节）：
两版（App Store 版 / 官网版）的差异只在能力表 `Sources/QuiteNote/App/AppEdition.swift` 里声明，
功能代码问 `AppEdition.current.capabilities`，不再写编译开关。现有 11 个文件里的开关
（启动器 / 在线更新 / 全局 ⌘V 监听）不一次性重构——改到哪迁到哪，迁完就从白名单删一行。

本脚本扫 `Sources/` 下所有 .swift：任何 `#if` 条件里出现 APP_STORE（含 `!APP_STORE`、
`APP_STORE || FOO` 这类组合）而文件不在白名单 → 打印 `文件:行号` 并以非零退出。
只认 `#if` 行；注释、字符串、`-D APP_STORE` 这类提到 APP_STORE 的不算。

用法：
    python3 tools/validate_edition_guards.py [仓库根目录]
自测：tools/test_validate_edition_guards.py
"""
import re
import sys
from pathlib import Path

# 能力表 + 现有 39 处所在文件（路径相对仓库根）。
# 把某处的 `#if APP_STORE` 迁到能力表之后，就从这里删掉那一行——删早了脚本会红，删晚了等于没迁。
ALLOWLIST = {
    "Sources/QuiteNote/App/AppEdition.swift",
    "Sources/QuiteNote/App/MainApp.swift",
    "Sources/QuiteNote/AppLauncher/AppLauncherView.swift",
    "Sources/QuiteNote/AppLauncher/AppLauncherViewModel.swift",
    "Sources/QuiteNote/AppLauncher/LauncherCommand.swift",
    "Sources/QuiteNote/AppLauncher/LauncherFile.swift",
    "Sources/QuiteNote/AppLauncher/LauncherFileSearch.swift",
    "Sources/QuiteNote/AppLauncher/LauncherWebSearch.swift",
    "Sources/QuiteNote/Input/KeyboardShortcutManager.swift",
    "Sources/QuiteNote/System/Update/UpdateManager.swift",
    "Sources/QuiteNote/System/Update/UpdateProgressUserDriver.swift",
    "Sources/QuiteNote/UI/SettingsTabs/LauncherSettingsTab.swift",
}

# `#if` 行（允许前导空白）；`#elseif` / `#else` 不带条件名，不会误中
IF_LINE = re.compile(r"^\s*#\s*if\b(.*)$")
# 把行尾注释切掉，免得 `#if FOO // 别写 APP_STORE` 被误判
TRAILING_COMMENT = re.compile(r"\s//.*$")
IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def line_violates(line: str) -> bool:
    """这一行是不是「条件里带 APP_STORE 的 #if」。"""
    m = IF_LINE.match(line)
    if not m:
        return False
    condition = TRAILING_COMMENT.sub("", m.group(1))
    return "APP_STORE" in IDENT.findall(condition)


def scan(repo: Path, allowlist=ALLOWLIST):
    """返回 [(相对路径, 行号, 行内容)]。"""
    hits = []
    for path in sorted((repo / "Sources").rglob("*.swift")):
        rel = path.relative_to(repo).as_posix()
        if rel in allowlist:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
            if line_violates(line):
                hits.append((rel, number, line.strip()))
    return hits


def main(argv):
    repo = Path(argv[1]).resolve() if len(argv) > 1 else Path(__file__).resolve().parents[1]
    hits = scan(repo)
    if not hits:
        print(f"✓ 版本开关护栏：Sources/ 下白名单外没有 `#if APP_STORE`（白名单 {len(ALLOWLIST)} 个文件）")
        return 0
    print(f"✗ 版本开关护栏：白名单外的 {len(hits)} 处 `#if APP_STORE`——去能力表问 `AppEdition.current.capabilities`，"
          f"别在功能代码里写编译开关（设计稿第 5 节）")
    for rel, number, text in hits:
        print(f"  {rel}:{number}: {text}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

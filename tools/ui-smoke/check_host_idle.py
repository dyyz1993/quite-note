#!/usr/bin/env python3
"""冒烟开跑前检查测试机有没有人在用：有人在用就不截屏、不合成输入，直接以明确的错误退出。

为什么要这道闸（2026-12-03）：冒烟会接管整块屏幕（点菜单、拖选区、全屏截图），而整屏截图会作为证据
上传到公开仓库。那天测试机上有人开着微信聊天，一次手工冒烟把聊天窗口拍了进去。从那以后冒烟 job
第一件事就是跑这个脚本。

判「有人在用」的三个信号，任一命中即停：
  1. 最近 120 秒内有键盘 / 鼠标 / 触控板输入（IOHIDSystem 的 HIDIdleTime）；
  2. 屏幕上有不属于冒烟基础设施的窗口（按窗口 owner 判断，层 0、尺寸 ≥ 80x40、不透明）；
  3. 前台应用不是访达 / 桌面（只记录；和 1 同时成立才停——人离开后前台停在别的应用是常态）。

用法（需要带 PyObjC 的 Python，比如测试机的 QuitenoteRunnerPython）:
  python3 check_host_idle.py            # 空闲 → exit 0；占用 → 打印原因，exit 3
  python3 check_host_idle.py --idle-seconds 120 --json

退出码: 0 = 空闲；3 = 占用；2 = 检查本身失败（按占用处理，宁可不起跑）
"""

import argparse
import collections
import json
import subprocess
import sys

try:
    from Quartz import CGWindowListCopyWindowInfo, kCGWindowListOptionOnScreenOnly, kCGNullWindowID
except ImportError:  # pragma: no cover - 只在没有 PyObjC 的机器上触发
    CGWindowListCopyWindowInfo = None

# 冒烟自己的东西：桌面 / Dock / 系统状态项 / 证据采集驱动 / 被测应用 / runner 的 Python
ALLOWED_OWNERS = {
    "Finder", "Dock", "SystemUIServer", "Control Center", "NotificationCenter", "Window Server",
    "Cua Driver", "Quite Note Dev", "QuiteNote", "Python", "python3", "Python.app",
}
# 「前台是桌面」按 bundle id 判：中文系统上访达显示为「访达」，按名字比会把它当成别的应用
DESKTOP_BUNDLE = "com.apple.finder"


def front_app() -> tuple[str, str]:
    """(显示名, bundle id)。没有前台应用时两者都是空串。"""
    out = subprocess.run(["bash", "-lc", 'A="$(lsappinfo front)"; [ -n "$A" ] && lsappinfo info -only name -only bundleid "$A"'],
                         capture_output=True, text=True).stdout

    def value(key: str) -> str:
        for line in out.splitlines():
            if line.startswith(f'"{key}"='):
                return line.split("=", 1)[1].strip('"')
        return ""

    return value("LSDisplayName"), value("CFBundleIdentifier")


def idle_seconds() -> int:
    out = subprocess.run(["bash", "-lc", "ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF/1000000000); exit}'"],
                         capture_output=True, text=True).stdout
    try:
        return int(out.strip())
    except ValueError:
        return -1


def foreign_windows(owners_allowed=ALLOWED_OWNERS, enumerate_windows=None) -> dict:
    """屏幕上（层 0、可见、不透明、尺寸 ≥ 80x40）不属于白名单 owner 的窗口，按 owner 计数。

    enumerate_windows：返回窗口字典列表的函数，缺省用 CGWindowListCopyWindowInfo（单测传假的）。"""
    if enumerate_windows is None:
        if CGWindowListCopyWindowInfo is None:
            return {"<无法枚举窗口>": 1}
        enumerate_windows = lambda: CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)
    owners = collections.Counter()
    for w in enumerate_windows() or []:
        bounds = w.get("kCGWindowBounds", {})
        if (w.get("kCGWindowLayer", 0) != 0 or bounds.get("Width", 0) < 80 or bounds.get("Height", 0) < 40
                or w.get("kCGWindowAlpha", 1) <= 0):
            continue
        owner = w.get("kCGWindowOwnerName", "?")
        if owner not in owners_allowed:
            owners[owner] += 1
    return dict(owners)


def decide(idle: int, front: str, foreign: dict, idle_limit: int = 120, is_desktop: bool = False) -> tuple[bool, list[str]]:
    """返回 (是否空闲, 原因列表)。纯函数，单测在这里下功夫。

    front 只用于显示；is_desktop 表示前台是桌面（访达），由调用方按 bundle id 判。"""
    reasons = []
    if 0 <= idle < idle_limit:
        reasons.append(f"{idle} 秒前还有键鼠输入")
        if not is_desktop and front:
            reasons.append(f"前台应用是「{front}」")
    if idle < 0:
        reasons.append("读不到键鼠空闲时间（按占用处理）")
    if foreign:
        reasons.append("屏幕上有别的应用的窗口：" + "、".join(f"{k}（{v} 个）" for k, v in foreign.items()))
    return (not reasons), reasons


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="测试机占用检查：有人在用就不跑冒烟")
    ap.add_argument("--idle-seconds", type=int, default=120, help="最近多少秒内有输入算占用")
    ap.add_argument("--json", action="store_true", help="以 JSON 输出检查结果")
    args = ap.parse_args(argv)

    front, front_bundle = front_app()
    idle, foreign = idle_seconds(), foreign_windows()
    free, reasons = decide(idle, front, foreign, args.idle_seconds, is_desktop=front_bundle == DESKTOP_BUNDLE)
    result = {"free": free, "front": front, "front_bundle": front_bundle, "idle_seconds": idle,
              "foreign_windows": foreign, "reasons": reasons}
    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    elif free:
        print(f"测试机空闲：前台={front or '桌面'} 键鼠空闲={idle}s 屏幕上没有别的应用窗口")
    else:
        print("测试机正被占用，冒烟不运行——" + "；".join(reasons))
    return 0 if free else 3


if __name__ == "__main__":
    sys.exit(main())

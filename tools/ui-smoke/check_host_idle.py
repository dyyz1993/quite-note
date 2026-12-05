#!/usr/bin/env python3
"""冒烟开跑前检查测试机有没有人在用：有人在用就不截屏、不合成输入，直接以明确的错误退出。

为什么要这道闸（2026-12-03）：冒烟会接管整块屏幕（点菜单、拖选区、全屏截图），而整屏截图会作为证据
上传到公开仓库。那天测试机上有人开着微信聊天，一次手工冒烟把聊天窗口拍了进去。从那以后冒烟 job
第一件事就是跑这个脚本。

判「有人在用」的三个信号，任一命中即停：
  1. 最近 120 秒内有键盘 / 鼠标 / 触控板输入（IOHIDSystem 的 HIDIdleTime）；
  2. 屏幕上有不属于冒烟基础设施的窗口（按窗口 owner 判断，层 0、尺寸 ≥ 80x40、不透明；系统弹窗
     UserNotificationCenter / CoreServicesUIAgent 和通知中心的横幅 / 提醒不分层，只要在屏就算）；
  3. 前台应用不是访达 / 桌面（只记录；和 1 同时成立才停——人离开后前台停在别的应用是常态）。

冒烟自己的合成输入也会重置 HIDIdleTime，所以连续两轮 CI 冒烟背靠背时，第二轮会被信号 1 误拦。
run_ui_smoke.sh 把每一轮的 [开始, 结束] 写进 LAST_RUN_MARKER；最近一次输入落在这个窗口里就是
上一轮冒烟自己的，不算有人在用。窗口之外（冒烟结束后有人碰了键鼠）照常拦。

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
import time

try:
    from Quartz import CGWindowListCopyWindowInfo, kCGWindowListOptionOnScreenOnly, kCGNullWindowID
except ImportError:  # pragma: no cover - 只在没有 PyObjC 的机器上触发
    CGWindowListCopyWindowInfo = None

# 冒烟自己的东西：桌面 / Dock / 系统状态项 / 证据采集驱动 / 被测应用 / runner 的 Python
ALLOWED_OWNERS = {
    "Finder", "Dock", "SystemUIServer", "Control Center", "NotificationCenter", "Window Server",
    "Cua Driver", "Quite Note Dev", "QuiteNote", "Python", "python3", "Python.app",
}
# 系统弹窗（TCC 授权框、提示框）挂在高窗口层，按「层 0」过滤会漏：2026-12-03 一个麦克风授权框在屏幕上
# 挂了 14 分钟、跨了两轮冒烟，截图里全有它，闸门一次没拦。这些进程的窗口只要在屏就算占用
PROMPT_OWNERS = {"UserNotificationCenter", "CoreServicesUIAgent"}
# 通知中心的横幅 / 提醒画在一块整屏透明画布上（层 23）：画布出现在「在屏」列表里 = 屏幕角上有通知正显示着，
# 提醒关掉它就不在屏了（2026-12-05 实测）。那天一条「后台项目已添加」的提醒在测试机右上角挂了至少 20 分钟、
# 跨了四轮手工冒烟，截图角上全有它，闸门一次没拦（不在层 0）。名字随系统语言变：中文系统叫「通知中心」
BANNER_OWNERS = {"NotificationCenter", "通知中心"}
# 「前台是桌面」按 bundle id 判：中文系统上访达显示为「访达」，按名字比会把它当成别的应用
DESKTOP_BUNDLE = "com.apple.finder"
# 上一轮冒烟自己写的 {"run_id", "start", "end"}（epoch 秒）。run_ui_smoke.sh 里是同一个路径，改一处要改两处
LAST_RUN_MARKER = "/tmp/quitenote-ui-smoke/last-run.json"
# 冒烟结束时刻之后这么久以内的输入仍算冒烟自己的（收尾点击 / 时钟误差）
OWN_RUN_SLACK_SECONDS = 2.0


def last_run_window(path=LAST_RUN_MARKER):
    """上一轮冒烟的 (开始, 结束) 墙钟时间；没有记录 / 记录坏了返回 None。"""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        start, end = float(data["start"]), float(data["end"])
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return (start, end) if start <= end else None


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
    """屏幕上（层 0、可见、不透明、尺寸 ≥ 80x40）不属于白名单 owner 的窗口，按 owner 计数；
    系统弹窗和通知中心的横幅不分层，只要在屏就算。

    enumerate_windows：返回窗口字典列表的函数，缺省用 CGWindowListCopyWindowInfo（单测传假的）。"""
    if enumerate_windows is None:
        if CGWindowListCopyWindowInfo is None:
            return {"<无法枚举窗口>": 1}
        enumerate_windows = lambda: CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)
    owners = collections.Counter()
    for w in enumerate_windows() or []:
        bounds = w.get("kCGWindowBounds", {})
        owner = w.get("kCGWindowOwnerName", "?")
        if bounds.get("Width", 0) < 80 or bounds.get("Height", 0) < 40 or w.get("kCGWindowAlpha", 1) <= 0:
            continue
        if owner in BANNER_OWNERS:
            owners[f"{owner}的通知横幅"] += 1
            continue
        if w.get("kCGWindowLayer", 0) != 0 and owner not in PROMPT_OWNERS:
            continue
        # 系统弹窗不能被白名单放行：它挂在屏上就说明机器处在意外状态
        if owner in PROMPT_OWNERS or owner not in owners_allowed:
            owners[owner] += 1
    return dict(owners)


def input_belongs_to_own_run(idle: int, own_run=None, now=None, slack: float = OWN_RUN_SLACK_SECONDS) -> bool:
    """最近一次键鼠输入（now - idle）是否落在上一轮冒烟的 [开始, 结束 + slack] 里。"""
    if own_run is None or idle < 0:
        return False
    last_input_at = (time.time() if now is None else now) - idle
    return own_run[0] <= last_input_at <= own_run[1] + slack


def decide(idle: int, front: str, foreign: dict, idle_limit: int = 120, is_desktop: bool = False,
           own_run=None, now=None) -> tuple[bool, list[str]]:
    """返回 (是否空闲, 原因列表)。纯函数，单测在这里下功夫。

    front 只用于显示；is_desktop 表示前台是桌面（访达），由调用方按 bundle id 判；
    own_run = 上一轮冒烟的 (开始, 结束)，最近一次输入若是它自己的合成输入就不算有人在用。"""
    reasons = []
    if 0 <= idle < idle_limit and not input_belongs_to_own_run(idle, own_run, now):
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
    # 路径在调用时查模块变量（不靠 last_run_window 的默认参数）：单测要能把记录指到临时文件上
    own_run = last_run_window(LAST_RUN_MARKER)
    free, reasons = decide(idle, front, foreign, args.idle_seconds, is_desktop=front_bundle == DESKTOP_BUNDLE, own_run=own_run)
    result = {"free": free, "front": front, "front_bundle": front_bundle, "idle_seconds": idle,
              "foreign_windows": foreign, "last_run": own_run, "reasons": reasons}
    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    elif free:
        own = f"，最近一次输入是上一轮冒烟自己的（结束于 {int(time.time() - own_run[1])} 秒前）" \
            if own_run and 0 <= idle < args.idle_seconds else ""
        print(f"测试机空闲：前台={front or '桌面'} 键鼠空闲={idle}s 屏幕上没有别的应用窗口{own}")
    else:
        print("测试机正被占用，冒烟不运行——" + "；".join(reasons))
    return 0 if free else 3


if __name__ == "__main__":
    sys.exit(main())

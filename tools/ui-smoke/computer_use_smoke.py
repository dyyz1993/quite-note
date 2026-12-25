#!/usr/bin/env python3
"""Accessibility-driven smoke driver for Quite Note Dev.

The driver intentionally keeps interactions deterministic: AX first, window-relative
coordinates only as a fallback. It is designed to be reusable by Computer Use agents
and local regression scripts without depending on OCR.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import re
import subprocess
import sys
import time
import signal
from dataclasses import asdict, dataclass
from datetime import datetime, timezone
from pathlib import Path

try:
    import Quartz
    from AppKit import NSWorkspace
    from ApplicationServices import (
        AXUIElementCopyElementAtPosition,
        AXUIElementSetAttributeValue,
        AXIsProcessTrusted,
        AXValueGetValue,
        kAXValueAttribute,
        kAXValueCGPointType,
        kAXValueCGSizeType,
    )
except ImportError:  # The remote test Mac boots before pip dependencies are installed.
    Quartz = None
    AXIsProcessTrusted = None
    NSWorkspace = None
    kAXValueAttribute = None
    AXUIElementCopyElementAtPosition = None
    AXUIElementSetAttributeValue = None
    AXValueGetValue = None
    kAXValueCGPointType = None
    kAXValueCGSizeType = None


APP_NAME = "Quite Note Dev"
CUA = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"
SETTLE_SECONDS = 0.35
_target_ax_identifier = ""
driver_global = None
app_path_global = None    # the Dev bundle under test (--app-path); quick entry hands URLs to that exact bundle


class BlockedError(RuntimeError):
    """A system prerequisite prevents meaningful UI execution."""


class ScreenRecorder:
    """Continuous recording with a timestamped frame fallback."""

    def __init__(self, run_dir: Path, name: str = "ui-recording.mov"):
        self.run_dir = run_dir
        self.path = run_dir / "recordings" / name
        self.frame_root = run_dir / "recordings" / "frames"
        self.frames: list[str] = []
        self.unavailable_path = run_dir / "recordings" / "ui-recording.unavailable.txt"
        self.path.parent.mkdir(parents=True, exist_ok=True)
        # -k renders clicks in the movie, which is essential when reviewing
        # keyboard focus and transient panel interactions.
        self.process = subprocess.Popen(
            ["screencapture", "-v", "-k", str(self.path)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
        time.sleep(0.5)
        if self.process.poll() is not None:
            # Screen Recording TCC can lapse for a runner after a macOS update.
            # Keep the deterministic AX smoke path usable while surfacing the loss.
            detail = self.process.stderr.read().decode(errors="replace").strip()
            print(f"WARNING: continuous UI recording unavailable: {detail}", file=sys.stderr)
            self.process = None
            self.unavailable_path.write_text(detail + "\n")
            self.frame_root.mkdir(parents=True, exist_ok=True)

    @property
    def evidence_label(self) -> str:
        return str(self.path.relative_to(self.path.parents[1]))

    def stop(self) -> str:
        if self.process is not None and self.process.poll() is None:
            self.process.send_signal(signal.SIGINT)
            try:
                self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait(timeout=5)
        if self.path.exists() and self.path.stat().st_size > 0:
            return self.evidence_label
        if self.frames:
            index_path = self.run_dir / "recordings" / "frames.json"
            index_path.write_text(json.dumps({"frames": self.frames}, ensure_ascii=False, indent=2) + "\n")
            return str(index_path.relative_to(self.run_dir))
        return self.unavailable_path.relative_to(self.run_dir).as_posix()

    def capture_fallback_frame(self, event: str) -> str:
        """Ask the isolated Dev app for its front window, then try desktop capture."""
        safe = "".join(c if c.isalnum() or c in "-_" else "-" for c in event)
        stem = f"frame-{len(self.frames):04d}-{safe}-{time.time_ns()}"
        path = self.frame_root / f"{stem}.png"
        self.frame_root.mkdir(parents=True, exist_ok=True)
        requests = self.path.parent / "requests"
        requests.mkdir(parents=True, exist_ok=True)
        request = requests / f"{stem}.request"
        request.write_text(event + "\n")
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            if path.exists() and path.stat().st_size > 0:
                break
            time.sleep(0.05)
        request.unlink(missing_ok=True)
        if path.exists() and path.stat().st_size > 0:
            return self._record_frame(path)
        try:
            completed = subprocess.run(
                ["/usr/sbin/screencapture", "-x", str(path)],
                check=False,
                timeout=5,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            return ""
        if completed.returncode != 0 or not path.exists() or path.stat().st_size == 0:
            return ""
        return self._record_frame(path)

    def _record_frame(self, path: Path) -> str:
        relative = path.relative_to(self.run_dir).as_posix()
        self.frames.append(relative)
        append_timeline(self.run_dir, "evidence.frame", {"path": relative})
        return relative


@dataclass
class Step:
    name: str
    status: str
    duration_ms: int
    reason: str = ""
    evidence: str = ""
    selector: str = ""


class Run:
    def __init__(self, run_dir: Path, evidence: str, video_recorder: ScreenRecorder | None = None, planned: int | None = None):
        self.run_dir = run_dir
        self.evidence = evidence
        self.video_recorder = video_recorder
        self.results: list[Step] = []
        self.planned = planned

    def record(self, name: str, fn) -> None:
        started = time.monotonic()
        evidence = ""
        detail = ""
        if self.evidence == "full":
            evidence = self.capture(f"{name}-before")
        elif self.video_recorder is not None and self.video_recorder.process is None:
            self.video_recorder.capture_fallback_frame(f"{name}-before")
        try:
            detail = fn() or ""
            if self.evidence == "full":
                evidence = self.capture(name)
            if self.video_recorder is not None and self.evidence != "full" and self.video_recorder.process is None:
                self.video_recorder.capture_fallback_frame(f"{name}-after")
            result = Step(name, "PASS", int((time.monotonic() - started) * 1000), reason=detail, evidence=evidence)
        except Exception as exc:  # Keep later suites independent.
            status = "BLOCKED" if isinstance(exc, BlockedError) else "FAIL"
            result = Step(
                name,
                status,
                int((time.monotonic() - started) * 1000),
                reason=f"{type(exc).__name__}: {exc}",
            )
            evidence = self.capture(name)
            if self.video_recorder is not None and self.evidence != "full" and self.video_recorder.process is None:
                self.video_recorder.capture_fallback_frame(f"{name}-failure")
            result.evidence = evidence
        if not detail and self.video_recorder and self.video_recorder.process is not None:
            result.evidence = self.video_recorder.evidence_label
        self.results.append(result)
        self.write()

    def capture(self, name: str) -> str:
        if self.video_recorder and self.video_recorder.process is None:
            return self.video_recorder.capture_fallback_frame(name)
        safe = "".join(c if c.isalnum() or c in "-_" else "-" for c in name)
        path = self.run_dir / "screenshots" / f"{safe}-{int(time.time())}.png"
        try:
            completed = subprocess.run(["/usr/sbin/screencapture", "-x", str(path)], check=False, timeout=5, stderr=subprocess.DEVNULL)
            if completed.returncode == 0 and path.exists() and path.stat().st_size > 0:
                return str(path.relative_to(self.run_dir))
        except Exception:
            pass
        return self.video_recorder.capture_fallback_frame(name) if self.video_recorder else ""

    def write(self) -> None:
        statuses = [r.status for r in self.results]
        blocked = any(r.status == "BLOCKED" for r in self.results)
        overall = "BLOCKED" if blocked else ("PASS" if statuses and all(s in ("PASS", "SKIP") for s in statuses) else "FAIL")
        # 每个用例跑完都会重写这份报告：计划数没跑满之前它只是中间快照，抬头不能写 PASS
        # （2026-12-06 一份 9 / 11 的快照被当成了结论）。driver 收尾时把 planned 清掉，之后写出的才是结论。
        in_progress = self.planned is not None and len(self.results) < self.planned
        report = {
            "status": "IN PROGRESS" if in_progress else overall,
            "planned_cases": self.planned,
            "started_at": self.results[0].name if False else None,
            "results": [asdict(r) for r in self.results],
        }
        (self.run_dir / "report.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")

        if in_progress:
            verdict = f"Result: **IN PROGRESS**（已跑 {len(self.results)} / 计划 {self.planned} 个用例，跑完才有结论；已跑的里面：{overall}）"
        else:
            verdict = f"Result: **{overall}**"
        lines = ["# Quite Note UI Smoke Report", "", verdict, ""]
        lines += ["| Case | Result | ms | Selector | Evidence / reason |", "|---|---|---:|---|---|"]
        for r in self.results:
            detail = f"{r.evidence} ({r.reason})" if r.evidence and r.reason else (r.evidence or r.reason)
            lines.append(f"| {r.name} | {r.status} | {r.duration_ms} | `{r.selector}` | {detail} |")
        (self.run_dir / "report.md").write_text("\n".join(lines) + "\n")


class AXDriver:
    def __init__(self, pid: int):
        if Quartz is None:
            raise BlockedError("PyObjC is required on the UI execution Mac")
        from ApplicationServices import AXUIElementCreateApplication, AXUIElementPerformAction
        self.element = AXUIElementCreateApplication(pid)
        self.pid = pid

    def foreground_floating_window(self) -> dict | None:
        candidates = self.windows()
        if not candidates:
            return None
        candidates.sort(key=lambda w: (w["frame"][3] < 600, w["frame"][3], w["frame"][2]), reverse=True)
        selected = candidates[0]
        # CGWindow bounds are in scaled screen points; AX hit testing is in global
        # points. Query the AX window frame at the CG center and replace the shell
        # frame so probes land in the exact SwiftUI hosting-view coordinate space.
        center_x = selected["frame"][0] + selected["frame"][2] / 2
        center_y = selected["frame"][1] + selected["frame"][3] / 2
        element = self.element_at(center_x, center_y)
        if element is not None:
            frame = self.bounding_frame(element)
            if frame and frame[2] > 100 and frame[3] > 60:
                return {"id": selected["id"], "title": selected["title"], "frame": list(frame)}
        return selected

    def windows(self) -> list[dict]:
        rows = Quartz.CGWindowListCopyWindowInfo(
            Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
            Quartz.kCGNullWindowID,
        )
        found = []
        for row in rows:
            owner_pid = int(row.get("kCGWindowOwnerPID", 0) or 0)
            if owner_pid != self.pid or not row.get("kCGWindowBounds"):
                continue
            bounds = dict(row["kCGWindowBounds"])
            found.append(
                {
                    "id": row.get("kCGWindowNumber", 0),
                    "title": row.get("kCGWindowName", ""),
                    "frame": [float(bounds.get("X", 0)), float(bounds.get("Y", 0)), float(bounds.get("Width", 0)), float(bounds.get("Height", 0))],
                }
            )
        return found

    def bounding_frame(self, element):
        position = self.attribute("AXPosition", element)
        size = self.attribute("AXSize", element)
        if position is None or size is None:
            return None
        # pyobjc 10 对 AXValue 不自动解包：AXPosition/AXSize 会返回 AXValueRef
        # （旧桥接直接给 CGPoint/CGSize），统一在取值时双兼容解包
        if not hasattr(position, "x"):
            ok, position = AXValueGetValue(position, kAXValueCGPointType, None)
            if not ok:
                return None
        if not hasattr(size, "width"):
            ok, size = AXValueGetValue(size, kAXValueCGSizeType, None)
            if not ok:
                return None
        x = float(position.x)
        y = float(position.y)
        width = float(size.width)
        height = float(size.height)
        return x, y, width, height

    def element_at(self, x: float, y: float):
        error, element = AXUIElementCopyElementAtPosition(self.element, x, y, None)
        return element if error == 0 else None

    def set_value(self, element, value: str) -> None:
        error = AXUIElementSetAttributeValue(element, kAXValueAttribute, value)
        if error != 0:
            raise RuntimeError(f"AX set value failed: {error}")

    def press(self, element) -> None:
        from ApplicationServices import AXUIElementPerformAction
        error = AXUIElementPerformAction(element, "AXPress")
        if error != 0:
            raise RuntimeError(f"AX press failed: {error}")

    def status_menu_item(self, title: str):
        children = self.attribute("AXChildren") or []
        # The menu-extra bar is the last child of the application element.
        menu = children[-1]
        items = self.attribute("AXChildren", menu) or []
        if not items:
            raise RuntimeError("status menu is unavailable")
        item = items[0]
        # A menu left open by a previous suite (launch discovery) exposes its
        # dropdown already; pressing the extra again would toggle it closed.
        dropdowns = self.attribute("AXChildren", item) or []
        if not dropdowns:
            # Opening the transient menu is allowed to return actionFailed; the
            # dropdown is still exposed for subsequent AX enumeration.
            try:
                self.press(item)
            except RuntimeError as exc:
                if "AX press failed" not in str(exc):
                    raise
            time.sleep(0.3)
            dropdowns = self.attribute("AXChildren", item) or []
            if not dropdowns:
                raise RuntimeError("status menu dropdown did not open")
        for menu_item in self.attribute("AXChildren", dropdowns[0]) or []:
            if self.attribute("AXTitle", menu_item) == title:
                return menu_item
        raise RuntimeError(f"status menu item not found: {title}")

    def close_status_menu(self) -> bool:
        """Best-effort dismiss of the transient status menu (toggle press)."""
        children = self.attribute("AXChildren") or []
        if not children:
            return True
        items = self.attribute("AXChildren", children[-1]) or []
        if not items:
            return True
        item = items[0]
        if not (self.attribute("AXChildren", item) or []):
            return True
        try:
            self.press(item)
        except RuntimeError:
            pass
        deadline = time.monotonic() + 1.5
        while time.monotonic() < deadline:
            if not (self.attribute("AXChildren", item) or []):
                return True
            time.sleep(0.1)
        return False

    def ax_windows(self) -> list[dict]:
        """Windows as reported by the app's own AX hierarchy.

        The main 520x640 NSPanel is exposed through AXWindows from process
        start, while CGWindowListCopyWindowInfo may omit it for the first
        seconds (measured on xyz-mac 2026-11-28: AX had it at launch, CG only
        listed the status item until the first menu interaction woke the
        WindowServer ordering). Launch assertions therefore poll both channels.
        """
        ref = self.attribute("AXWindows")
        if ref is None:
            return []
        found = []
        for window in list(ref):
            frame = self.bounding_frame(window)
            if frame:
                found.append({"title": str(self.attribute("AXTitle", window) or ""), "frame": list(frame)})
        return found

    def ax_window_elements(self) -> list:
        """Live AX element refs for the app's windows (for subtree walks)."""
        ref = self.attribute("AXWindows")
        return list(ref) if ref is not None else []

    def attribute(self, name: str, element=None):
        from ApplicationServices import AXUIElementCopyAttributeValue
        target = self.element if element is None else element
        error, value = AXUIElementCopyAttributeValue(target, name, None)
        return value if error == 0 else None


def app_pid() -> int:
    if NSWorkspace is not None:
        for app in NSWorkspace.sharedWorkspace().runningApplications():
            if app.bundleIdentifier() == "com.quitenote.app.dev":
                return app.processIdentifier()
    script = "tell application \"System Events\" to get unix id of first process whose bundle identifier is \"com.quitenote.app.dev\""
    result = subprocess.run(["osascript", "-e", script], capture_output=True, text=True, timeout=5)
    if result.returncode == 0 and result.stdout.strip().isdigit():
        return int(result.stdout.strip())
    raise RuntimeError("Quite Note Dev is not running")


# ---------------------------------------------------------------------------
# Window / AX-tree assertion helpers. These are pure functions over plain data
# (window frames, collected AX entries) so test_evidence.py can prove each
# assertion red with known-bad samples without any AX session.
# ---------------------------------------------------------------------------

# Measured on xyz-mac (2026-11-28, artifact a4911402): main panel AXWindow and
# CG window both report exactly 520x640; the interval mirrors smoke_flash_notes
# and leaves room for window chrome deltas across macOS versions.
MAIN_PANEL_WIDTH_RANGE = (480, 560)
MAIN_PANEL_HEIGHT_RANGE = (600, 680)

# Settings opens as an overlay INSIDE the main panel window (FloatingRootView
# swaps the content; the 520x640 window frame does not change).
SETTINGS_OPEN_MARKER = "偏好设置"            # settings overlay header (AXValue of AXStaticText)
SETTINGS_TAB_DESCS = ("AI", "记录", "剪贴板")  # TabButtonLucide buttons expose AXDescription
SETTINGS_CLOSE_DESC = "chevron left"          # header back button (Lucide icon description)
SETTINGS_GEAR_DESC = "settings"               # panel header gear toggling showSettings
HISTORY_TAB_MARKER = "自动去重"              # 记录 Tab 内容（默认打开的 Tab；AI 已挪到「快捷入口」之后）
CLIPBOARD_TAB_MARKER = "启用剪贴板历史"        # clipboard tab content, absent on every other tab
SETTINGS_SETTLE_SECONDS = 0.5                 # overlay slide-in/out is a 300ms transition


def window_of_size(frames, width_range, height_range):
    """First [x, y, w, h] frame whose size falls inside both ranges (inclusive)."""
    for frame in frames or []:
        if len(frame) != 4:
            continue
        width, height = frame[2], frame[3]
        if width_range[0] <= width <= width_range[1] and height_range[0] <= height <= height_range[1]:
            return list(frame)
    return None


def find_panel_frame(frames):
    return window_of_size(frames, MAIN_PANEL_WIDTH_RANGE, MAIN_PANEL_HEIGHT_RANGE)


def find_entry(entries, role=None, desc=None, title=None, value_prefix=None, value_equals=None):
    """First collected AX entry matching all given criteria; None when absent."""
    for entry in entries or []:
        if role is not None and entry.get("role") != role:
            continue
        if desc is not None and entry.get("desc") != desc:
            continue
        if title is not None and entry.get("title") != title:
            continue
        if value_prefix is not None and not str(entry.get("value") or "").startswith(value_prefix):
            continue
        if value_equals is not None and entry.get("value") != value_equals:
            continue
        return entry
    return None


def require_entry(entries, what, **match):
    entry = find_entry(entries, **match)
    if entry is None:
        raise RuntimeError(f"{what} not found in AX tree (match={match})")
    return entry


def settings_overlay_present(entries) -> bool:
    """True when the settings overlay content is in the tree.

    Any settings-only marker counts (header text or a tab button), so a
    half-rendered overlay still reads as present; the notes view exposes none
    of these labels."""
    if find_entry(entries, role="AXStaticText", value_equals=SETTINGS_OPEN_MARKER):
        return True
    return any(find_entry(entries, role="AXButton", desc=desc) for desc in SETTINGS_TAB_DESCS)


def summarize_entries(entries, limit=8):
    parts = []
    for entry in (entries or [])[:limit]:
        label = entry.get("desc") or entry.get("title") or entry.get("value") or entry.get("role")
        parts.append(str(label)[:24])
    return "[" + ", ".join(parts) + "]"


def validate_accessibility() -> str:
    if AXIsProcessTrusted is not None and not AXIsProcessTrusted():
        raise BlockedError("Accessibility permission is not granted to the runner")
    if AXIsProcessTrusted is None:
        # PyObjC is unavailable; System Events cannot fully substitute AX trust.
        return "PyObjC unavailable; using osascript/CGWindow fallback"
    return ""


def validate_storage(run: Run) -> str:
    ensure_manifest(run)
    manifest = json.loads((run.run_dir / "manifest.json").read_text())
    root = Path(manifest["storage_root"])
    if not root.is_dir():
        raise RuntimeError(f"storage root missing: {root}")
    return str(root)


def smoke_launch(run: Run, driver: AXDriver) -> str:
    # Menu-bar apps may start collapsed; process + isolated storage are the launch
    # contract. Panel visibility is asserted here with the "windows by size, not
    # count" rule: at least one app-owned known-size window must be resolvable,
    # and the status menu must expose its items through AX (discovery only).
    if app_pid() <= 0:
        raise RuntimeError("Dev process missing")
    storage = validate_storage(run)
    frame = None
    channel = ""
    cg_frames: list = []
    ax_frames: list = []
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        cg_frames = [w["frame"] for w in driver.windows()]
        ax_frames = [w["frame"] for w in driver.ax_windows()]
        frame = find_panel_frame(cg_frames)
        channel = "cgwindow"
        if frame is None:
            frame = find_panel_frame(ax_frames)
            channel = "ax"
        if frame is not None:
            break
        time.sleep(0.2)
    if frame is None:
        raise RuntimeError(
            f"no app-owned window sized {MAIN_PANEL_WIDTH_RANGE[0]}-{MAIN_PANEL_WIDTH_RANGE[1]}x"
            f"{MAIN_PANEL_HEIGHT_RANGE[0]}-{MAIN_PANEL_HEIGHT_RANGE[1]} visible after launch; "
            f"cgwindows={cg_frames} axwindows={ax_frames}")
    # Discovery only: AX must be able to locate the fixed menu item without any
    # key presses. The transient menu is closed again right after.
    driver.status_menu_item("剪贴板历史")
    menu_closed = driver.close_status_menu()
    detail = f"main {int(frame[2])}x{int(frame[3])} panel exposed via {channel}; status menu item 剪贴板历史 discoverable"
    if not menu_closed:
        detail += " (menu stays open; later suites tolerate it)"
    detail += f"; storage={storage}"
    return detail


def ensure_manifest(run: Run) -> None:
    manifest = run.run_dir / "manifest.json"
    if not manifest.exists():
        manifest.write_text(json.dumps({"storage_root": os.environ.get("QN_TEST_STORAGE_ROOT", "/tmp/quitenote-ui-manual")}))


CLIPBOARD_PANEL = ((700, 800), (490, 550))   # 760x520 实测
# 640 宽；高度随内容自适应（2026-12-03 实测：扫描中 ≈ 300+，两条搜索结果只有 220——旧下限 300 会把结果态筛掉）
LAUNCHER_PANEL = ((620, 660), (150, 800))
LAUNCHER_QUERY = "quite"                       # 被测应用 Quite Note Dev 一定在（"finder" 在中文系统上叫「访达」查不到）
LAUNCHER_RESULT = "quite note dev"             # 结果行里要出现被测应用自己的名字


def smoke_clipboard(run: Run, driver: AXDriver) -> str:
    if not driver.windows():
        raise RuntimeError("app has no visible window before clipboard invocation")

    def panel_visible() -> bool:
        # The AX tree on the remote Mac can include thousands of transient menu
        # nodes. The 760x520 popUpMenu panel is deterministic and cheaper.
        return any(
            700 <= w["frame"][2] <= 800 and 490 <= w["frame"][3] <= 550
            for w in driver.windows()
        )

    if not panel_visible():
        _press_status_menu_item("剪贴板历史")
    _activate_app()
    time.sleep(0.1)
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        if panel_visible():
            search = _find_ax_element_by_identifier("clipboard.search_field")
            if search is None:
                raise RuntimeError("clipboard search field is unavailable")
            driver.set_value(search, "QNUI_SMOKE_CLIP")
            # 「能搜索」要断言结果，不是只把词填进去：列表里要出现命中的行，右侧详情要出来
            # 命中的行和右侧详情都是带 QNUI_SMOKE_CLIP 的文字；搜索框本身也是，按角色排掉。
            # 夹具里 3 条记录含这个词，所以去重后至少 3 段不同文字
            def mentions_token(e: dict) -> bool:
                return e["role"] != "AXTextField" and "QNUI_SMOKE_CLIP" in (e["title"] + e["value"])

            # 等到「≥ 3 段不同命中文字 + 详情」同时成立再判，而不是出现第一条命中就判：
            # 表格是分批上行的，2026-12-03 CI 实锤第一次轮询只看到 1 行就被判失败（之后面板里明明有 3 行）
            hits_deadline = time.monotonic() + 3.0
            texts: set[str] = set()
            detail: list[dict] = []
            while time.monotonic() < hits_deadline:
                entries = _panel_entries_in(CLIPBOARD_PANEL)
                texts = {e["title"] or e["value"] for e in entries if mentions_token(e)}
                detail = [e for e in entries if "左右键回归" in (e["title"] + e["value"])]
                if len(texts) >= 3 and detail:
                    break
                time.sleep(0.15)
            if len(texts) < 3 or not detail:
                dump = _describe_entries(_panel_entries_in(CLIPBOARD_PANEL))
                raise RuntimeError(
                    f"clipboard search QNUI_SMOKE_CLIP: {len(texts)} distinct hit text(s), detail {'visible' if detail else 'missing'}; panel texts: {dump}"
                )
            return (f"clipboard 760x520 panel exposed; search QNUI_SMOKE_CLIP → "
                    f"{len(texts)} distinct hit text(s), detail pane visible")
        time.sleep(0.1)
    raise RuntimeError("clipboard panel not exposed after invoking menu")


def smoke_launcher(run: Run, driver: AXDriver) -> str:
    if not driver.windows():
        raise RuntimeError("app has no visible window before launcher invocation")

    def panel_visible() -> bool:
        # Launcher NSPanel 的宽（640，在 620-660 里独一份）是最稳的信号。高度随内容自适应，
        # 上限是屏幕高度的 60%：初见 477（2026-11-20）、搜索出两条结果只有 220（2026-12-03），
        # 所以下限必须放低，否则「结果出来了」反而被判成面板不在
        return any(
            LAUNCHER_PANEL[0][0] <= w["frame"][2] <= LAUNCHER_PANEL[0][1] and LAUNCHER_PANEL[1][0] <= w["frame"][3] <= LAUNCHER_PANEL[1][1]
            for w in driver.windows()
        )

    if not panel_visible():
        _press_status_menu_item("应用启动器")
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline:
        if panel_visible():
            # 「能搜索」：填入查询后结果列表里要出现被测应用。面板刚打开时还在扫描应用目录
            # （「正在扫描应用目录…」），要等扫描结束、结果行出现才算；截图在断言之后才拍，
            # 拍到的就是结果而不是「正在扫描」
            search = _find_ax_element_by_identifier("launcher.search_field", LAUNCHER_PANEL)
            if search is None:
                raise RuntimeError("launcher search field is unavailable")
            # 查被测应用自己的名字：中英文系统都在（"finder" 在中文系统上叫「访达」，查不到）
            driver.set_value(search, LAUNCHER_QUERY)

            # 判「结果出来了」看两件事：结果行里有 Quite Note Dev，且面板上没有「正在扫描」。
            # 不能只查「文字里含查询词」——底栏「QuiteNote · 64 个应用」也含 quite，2026-12-03 实锤
            # 它在扫描中就让断言通过、截图拍到的还是转圈
            def panel_state() -> tuple[bool, list[str], str]:
                texts = [(e["title"] or e["value"] or "") for e in _panel_entries_in(LAUNCHER_PANEL)]
                rows = {t for t in texts if LAUNCHER_RESULT in t.lower() and not t.startswith("com.")}
                scanning = any("正在扫描" in t for t in texts)
                header = next((t for t in texts if t.endswith("个应用") and t[0].isdigit()), "")
                return bool(rows) and not scanning, sorted(rows), header

            started = time.monotonic()
            ready, rows, header = panel_state()
            while not ready and time.monotonic() - started < 10.0:
                time.sleep(0.15)
                ready, rows, header = panel_state()
            if not ready:
                dump = _describe_entries(_panel_entries_in(LAUNCHER_PANEL))
                raise RuntimeError(
                    f"launcher search {LAUNCHER_QUERY}: no result row for {LAUNCHER_RESULT!r} within 10 s "
                    f"(rows={rows}, header={header!r}); panel nodes: {dump}; windows: {_describe_windows()}")
            return (f"launcher panel exposed; search {LAUNCHER_QUERY} → {header or '?'}，结果行有 {', '.join(rows)} "
                    f"（{time.monotonic() - started:.1f}s 出结果，已停止扫描）")
        time.sleep(0.1)
    raise RuntimeError("launcher panel not exposed after invoking shortcut")


def _activate_app() -> None:
    if NSWorkspace is not None:
        for app in NSWorkspace.sharedWorkspace().runningApplications():
            if app.processIdentifier() == driver_global.pid:
                # macOS 13 can reject a normal activation for an accessory app in
                # the GUI launcher session. ActivateAll is the deterministic path.
                app.activateWithOptions_(0x00010000 | 0x00000010)
                return
    # 进程未出现在 NSWorkspace 清单（注册延迟）时不再硬失败：AXPress 菜单
    # 触发不强依赖 frontmost，让后续步骤自行验证效果。
    print("[activate] app not yet in runningApplications; continuing", file=sys.stderr)


def _press_status_menu_item(title: str) -> None:
    if driver_global is None:
        raise RuntimeError("AX driver is unavailable")
    item = driver_global.status_menu_item(title)
    _activate_app()
    time.sleep(0.2)
    driver_global.press(item)


def _keystroke(key: str, modifiers: list[str]) -> None:
    from Quartz import CGEventCreateKeyboardEvent, CGEventPost, CGEventSetFlags, CGEventSourceCreate, kCGEventFlagMaskAlternate, kCGEventFlagMaskCommand, kCGEventFlagMaskControl, kCGEventFlagMaskShift, kCGEventSourceStateHIDSystemState
    mask = 0
    for modifier in modifiers:
        mask |= {
            "command": kCGEventFlagMaskCommand,
            "option": kCGEventFlagMaskAlternate,
            "control": kCGEventFlagMaskControl,
            "shift": kCGEventFlagMaskShift,
        }[modifier]
    key_code = {" ": 49, "v": 9}.get(key.lower(), 0)
    source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState)
    for key_down in (True, False):
        event = CGEventCreateKeyboardEvent(source, key_code, key_down)
        CGEventSetFlags(event, mask)
        CGEventPost(kCGEventSourceStateHIDSystemState, event)
        time.sleep(0.05)


def _press_status_menu_item_system_events(title: str) -> None:
    script = f'''
    tell application "System Events"
      tell process "{APP_NAME}"
        set frontmost to true
        delay 0.4
        tell menu bar item 1 of menu bar 2
          perform action "AXPress"
          delay 0.5
          tell menu item "{title}" of menu 1
            perform action "AXPress"
          end tell
        end tell
        set frontmost to true
      end tell
    end tell
    '''
    subprocess.run(["osascript", "-e", script], check=True, timeout=15, capture_output=True, text=True)


def _invoke_shortcut(key_combo: str) -> None:
    keys = key_combo.split()
    script = (
        "tell application \"System Events\"\n"
        "  keystroke \"v\" using {command down, shift down}\n"
        "end tell"
    )
    subprocess.run(["osascript", "-e", script], check=True, timeout=15)


def _walk_ax(element, depth: int = 0, max_depth: int = 16):
    if depth > max_depth:
        return None
    identifiers = (
        _ax_string(_ax_attribute(element, "AXIdentifier")),
        _ax_string(_ax_attribute(element, "AXDescription")),
    )
    if _target_ax_identifier in identifiers:
        return element
    for child_ref in _ax_children(element):
        result = _walk_ax(child_ref, depth + 1, max_depth)
        if result is not None:
            return result
    return None


def _ax_attribute(element, attribute: str):
    from ApplicationServices import AXUIElementCopyAttributeValue
    value = None
    error, value = AXUIElementCopyAttributeValue(element, attribute, None)
    return value if error == 0 else None


def _ax_string(value) -> str:
    return str(value) if value is not None else ""


def _ax_children(element):
    ref = _ax_attribute(element, "AXChildren")
    return list(ref) if ref is not None else []


def _find_ax_element_by_identifier(identifier: str, panel: tuple = ((700, 800), (490, 550))):
    """按 accessibilityIdentifier / AXDescription 找控件；panel = ((宽下限, 宽上限), (高下限, 高上限))，
    默认是剪贴板面板。在面板顶部几个点做命中探测，比递归遍历整棵树便宜且不受超长列表影响。"""
    global _target_ax_identifier
    _target_ax_identifier = identifier
    # Prefer the known clipboard panel frame (760x520) over the generic foreground
    # window selector. NSStatusItem creates small layered companion windows that
    # can win that heuristic while pointing AX hit probes at menu chrome.
    candidates = [
        window for window in driver_global.windows()
        if panel[0][0] <= window["frame"][2] <= panel[0][1] and panel[1][0] <= window["frame"][3] <= panel[1][1]
    ]
    for window in candidates:
        x, y, width, height = window["frame"]
        for fraction in ((0.5, 0.055), (0.3, 0.06), (0.7, 0.06)):
            found = driver_global.element_at(x + width * fraction[0], y + height * fraction[1])
            if found is None:
                continue
            identifiers = (
                _ax_string(_ax_attribute(found, "AXIdentifier")),
                _ax_string(_ax_attribute(found, "AXDescription")),
            )
            if _target_ax_identifier in identifiers:
                return found
            # Some remote AX sessions omit the identifier during first hit resolution.
            # The clipboard panel has exactly one text field, so role is a stable
            # fallback without recursively traversing the large list tree.
            if _ax_string(_ax_attribute(found, "AXRole")) == "AXTextField":
                return found
    return None


def _raw_ax_entries(element, max_depth: int = 20, _depth: int = 0) -> list[dict]:
    """一棵 AX 子树里的全部带文字节点（任意角色），用来数列表行、找详情文字。

    collect_ax_entries 只收按钮 / 文本 / 复选框等有标签控件；表格行常常是 AXRow → AXCell →
    AXStaticText，所以这里不按角色过滤，收 role / title / value / description / identifier。
    AXMenu 整支剪掉（状态栏下拉展开时有几百个节点）。
    """
    if _depth > max_depth:
        return []
    role = _ax_string(_ax_attribute(element, "AXRole"))
    if role == "AXMenu":
        return []
    entry = {
        "role": role,
        "title": _ax_string(_ax_attribute(element, "AXTitle"))[:80],
        "value": _ax_string(_ax_attribute(element, "AXValue"))[:80],
        "desc": _ax_string(_ax_attribute(element, "AXDescription"))[:80],
        "id": _ax_string(_ax_attribute(element, "AXIdentifier")),
    }
    out = [entry]
    for child in _ax_children(element):
        out += _raw_ax_entries(child, max_depth, _depth + 1)
    return out


def _panel_root_by_hit_test(panel: tuple):
    """启动器面板不在 app 的 AXWindows 里（2026-12-03 实测：AX 窗口只有主面板），但从面板内部
    任意一点做 AX 命中测试能拿到元素。沿 AXParent 往上爬，爬到尺寸落在 panel 范围内的那一层
    （或爬到顶）就是面板子树的根。"""
    for window in driver_global.windows():
        x, y, width, height = window["frame"]
        if not (panel[0][0] <= width <= panel[0][1] and panel[1][0] <= height <= panel[1][1]):
            continue
        for fx, fy in ((0.5, 0.5), (0.5, 0.3), (0.3, 0.6), (0.7, 0.6)):
            element = driver_global.element_at(x + width * fx, y + height * fy)
            if element is None:
                continue
            node, top = element, element
            for _ in range(14):
                parent = _ax_attribute(node, "AXParent")
                if parent is None:
                    break
                node = parent
                top = parent
                frame = driver_global.bounding_frame(parent)
                if frame and panel[0][0] <= frame[2] <= panel[0][1] and panel[1][0] <= frame[3] <= panel[1][1]:
                    return parent
            frame = driver_global.bounding_frame(top)
            if frame and frame[2] >= panel[0][0] * 0.6:
                return top
    return None


def _panel_entries_in(panel: tuple) -> list[dict]:
    """面板里的全部节点：先按尺寸在 AXWindows 里找窗口；找不到（启动器面板）改用命中测试定位子树。"""
    if driver_global is None:
        return []
    entries: list[dict] = []
    for window in driver_global.ax_window_elements():
        frame = driver_global.bounding_frame(window)
        if not frame or not (panel[0][0] <= frame[2] <= panel[0][1] and panel[1][0] <= frame[3] <= panel[1][1]):
            continue
        entries += _raw_ax_entries(window)
    if entries:
        return entries
    root = _panel_root_by_hit_test(panel)
    return _raw_ax_entries(root) if root is not None else []


def _wait_panel_texts(panel: tuple, predicate, timeout: float) -> list[dict]:
    """轮询面板文字，直到出现满足 predicate 的节点（或超时返回当时的空结果）。"""
    deadline = time.monotonic() + timeout
    found: list[dict] = []
    while time.monotonic() < deadline:
        found = [e for e in _panel_entries_in(panel) if predicate(e)]
        if found:
            return found
        time.sleep(0.15)
    return found


def _describe_entries(entries: list[dict], limit: int = 60) -> str:
    """失败信息里带一份面板节点清单（角色 + 文字），免得为了看 AX 树再跑一轮。"""
    if not entries:
        return "(面板窗口不在 AX 树里，或者里面一个节点都没有)"
    return "; ".join(
        f"{e['role']}" + (f":{(e['title'] or e['value'] or e['desc'])[:40]}" if (e["title"] or e["value"] or e["desc"]) else "")
        for e in entries[:limit]
    ) + f" …（共 {len(entries)} 个节点）"


def _describe_windows() -> str:
    """app 所有 AX 窗口的尺寸，排查「面板找不到 / 尺寸过滤把它筛掉了」。"""
    out = []
    for window in driver_global.ax_window_elements():
        frame = driver_global.bounding_frame(window)
        out.append(f"{_ax_string(_ax_attribute(window, 'AXSubrole')) or _ax_string(_ax_attribute(window, 'AXRole'))}:{tuple(round(v) for v in frame) if frame else None}")
    return ", ".join(out[:12]) or "(AXWindows 为空)"


def collect_ax_entries(element, max_depth: int = 18, _depth: int = 0) -> list[dict]:
    """Snapshot an AX subtree as plain-data entries for label assertions.

    Collects only labeled, assertion-relevant controls (buttons, texts,
    checkboxes, fields) plus their live `ref` for AX presses. Transient status
    menus (AXMenu) are pruned: the status-item dropdown can add hundreds of
    nodes while open and is irrelevant to panel content assertions.
    """
    if _depth > max_depth:
        return []
    role = _ax_string(_ax_attribute(element, "AXRole"))
    if role == "AXMenu":
        return []
    entries: list[dict] = []
    title = _ax_string(_ax_attribute(element, "AXTitle"))
    value = _ax_string(_ax_attribute(element, "AXValue"))
    desc = _ax_string(_ax_attribute(element, "AXDescription"))
    help_text = _ax_string(_ax_attribute(element, "AXHelp"))
    labeled_role = role in ("AXButton", "AXStaticText", "AXCheckBox", "AXTextField", "AXPopUpButton")
    if labeled_role and (title or value or desc or help_text):
        frame = driver_global.bounding_frame(element) if driver_global is not None else None
        entries.append({
            "role": role,
            "title": title,
            "value": value[:120],
            "desc": desc,
            "help": help_text,
            "frame": list(frame) if frame else None,
            "ref": element,
        })
    for child in _ax_children(element):
        entries += collect_ax_entries(child, max_depth, _depth + 1)
    return entries


def collect_window_entries(driver: AXDriver) -> list[dict]:
    entries: list[dict] = []
    for window in driver.ax_window_elements():
        entries += collect_ax_entries(window)
    return entries


def smoke_settings(run: Run, driver: AXDriver) -> str:
    """Open the settings overlay, verify it is actually visible, switch one tab,
    close it again. Read-only: no toggle, no preference is written; the tab
    switch is transient UI state that dies with the panel.

    Settings is an overlay inside the fixed 520x640 main panel (the window
    frame does not change), so visibility is asserted through its content:
    header text, tab bar buttons, and per-tab content markers, all measured on
    xyz-mac 2026-11-28 (artifact a4911402).
    """
    # The launcher/clipboard quick panels of earlier suites may still be on
    # screen and would cover the main panel. They hide on focus loss; click a
    # neutral desktop spot and wait them out.
    dismissed = _dismiss_quick_panels()

    _press_status_menu_item("偏好设置")

    # 1. Visible: header static text + tab bar buttons + main-panel window.
    entries: list[dict] = []
    panel = None
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        entries = collect_window_entries(driver)
        panel = find_panel_frame([w["frame"] for w in driver.windows()]) \
            or find_panel_frame([w["frame"] for w in driver.ax_windows()])
        header = find_entry(entries, role="AXStaticText", value_equals=SETTINGS_OPEN_MARKER)
        tabs = [find_entry(entries, role="AXButton", desc=desc) for desc in SETTINGS_TAB_DESCS]
        if header is not None and panel is not None and all(tab is not None for tab in tabs):
            break
        time.sleep(0.2)
    else:
        raise RuntimeError(
            f"settings overlay not visible after opening: header="
            f"{find_entry(entries, role='AXStaticText', value_equals=SETTINGS_OPEN_MARKER) is not None}, "
            f"panel={panel}, tabs="
            f"{[find_entry(entries, role='AXButton', desc=d) is not None for d in SETTINGS_TAB_DESCS]}, "
            f"tree={summarize_entries(entries)}")
    # 内容区比 Tab 栏晚一拍渲染（2026-12-06 PR #70 实锤：一次性检查时只有头部 + Tab 按钮），
    # 标记要轮询等
    deadline = time.monotonic() + 5
    history_marker = None
    while time.monotonic() < deadline:
        history_marker = find_entry(collect_window_entries(driver), role="AXStaticText",
                                    value_equals=HISTORY_TAB_MARKER)
        if history_marker is not None:
            break
        time.sleep(0.2)
    if history_marker is None:
        raise RuntimeError(
            f"settings opened but initial history tab content missing ({HISTORY_TAB_MARKER}…); "
            f"tree={summarize_entries(collect_window_entries(driver))}")

    # 2. Switch to the clipboard tab and assert the content really changed.
    tab = require_entry(entries, "clipboard settings tab button", role="AXButton", desc="剪贴板")
    driver.press(tab["ref"])
    switched = False
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        switched_entries = collect_window_entries(driver)
        marker = find_entry(switched_entries, role="AXStaticText", value_equals=CLIPBOARD_TAB_MARKER)
        history_gone = find_entry(switched_entries, role="AXStaticText", value_equals=HISTORY_TAB_MARKER) is None
        if marker is not None and history_gone:
            switched = True
            break
        time.sleep(0.2)
    if not switched:
        raise RuntimeError(
            f"switching to clipboard tab did not change settings content "
            f"(marker={CLIPBOARD_TAB_MARKER} absent or history content still present)")
    # Evidence frame with the overlay open at rest: Run.record only shoots after
    # this function returns (mid slide-out), so without this the baseline never
    # shows the settings panel settled on the switched tab.
    time.sleep(SETTINGS_SETTLE_SECONDS)
    open_frame = run.capture("settings-open")

    # 3. Close: header back chevron first, panel-header gear as fallback.
    switched_entries = collect_window_entries(driver)
    close = find_entry(switched_entries, role="AXButton", desc=SETTINGS_CLOSE_DESC)
    if close is None:
        raise RuntimeError("settings close button (chevron left) not found")
    driver.press(close["ref"])
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline and settings_overlay_present(collect_window_entries(driver)):
        time.sleep(0.2)
    if settings_overlay_present(collect_window_entries(driver)):
        gear = find_entry(collect_window_entries(driver), role="AXButton", desc=SETTINGS_GEAR_DESC)
        if gear is None:
            raise RuntimeError("settings still open after close press and no gear fallback available")
        driver.press(gear["ref"])
        deadline = time.monotonic() + 4
        while time.monotonic() < deadline and settings_overlay_present(collect_window_entries(driver)):
            time.sleep(0.2)
    if settings_overlay_present(collect_window_entries(driver)):
        raise RuntimeError("settings overlay still visible after close")
    # Let the slide-out finish so the after-frame shows the closed state, not a
    # half-way overlay.
    time.sleep(SETTINGS_SETTLE_SECONDS)
    return (f"settings overlay visible in {int(panel[2])}x{int(panel[3])} panel, tab bar AX-reachable, "
            f"clipboard tab switch verified by content markers, closed"
            + (f"; open-frame={open_frame}" if open_frame else "")
            + (f" (dismissed quick panels first: {dismissed})" if dismissed else ""))


def _dismiss_quick_panels() -> str:
    """Hide launcher/clipboard quick panels (they auto-hide on focus loss)."""
    assert driver_global is not None

    def quick_panel_open() -> bool:
        return any(
            620 <= w["frame"][2] <= 660 or 700 <= w["frame"][2] <= 800
            for w in driver_global.windows()
        )

    if not quick_panel_open():
        return ""
    width, height = _main_display_size()
    _click_overlay(40.0, height / 2.0)  # neutral wallpaper spot, left edge
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline and quick_panel_open():
        time.sleep(0.2)
    return "launcher/clipboard panels" if not quick_panel_open() else "quick panels (dismiss may have failed)"


def smoke_flash_notes(run: Run, driver: AXDriver) -> str:
    # The floating panel is a non-titled NSPanel; its deterministic 520x640
    # frame is exposed on the GUI session at launch.
    windows = driver.windows()
    panel = find_panel_frame([w["frame"] for w in windows])
    if panel is None:
        raise RuntimeError(f"main panel not exposed; windows={windows}")
    hover = _check_sidebar_hover_labels(run, driver, panel)
    return f"main {int(panel[2])}x{int(panel[3])} panel exposed; {hover}"


# ---------------------------------------------------------------------------
# Quick entry through the quitenote:// URL scheme (2026-12-05). The URL is handed
# to LaunchServices exactly as another app, a script or a browser would hand it
# over, so the whole chain is under test: Info.plist CFBundleURLTypes →
# application(_:open:) → QuickEntryCommand.parse → QuickEntryService →
# RecordStore.addRecord. "Visible" is asserted in layers — the record's text is in
# the main panel's AX tree, the panel is on screen, and the app's own [QuickEntry]
# log line says the record was written (a record that arrived by another road, e.g.
# clipboard capture, cannot pass this case).
# ---------------------------------------------------------------------------
QUICK_ENTRY_TOKEN = "QNUI_SMOKE_URL_SCHEME"
QUICK_ENTRY_TIMEOUT_SECONDS = 6.0
QUICK_ENTRY_LOG_MARKER = "URL scheme 写入记录"      # QuickEntryService.performSave 的 info 日志
QUICK_ENTRY_SETTINGS_TAB = "快捷入口"               # TabButtonLucide 的 AXDescription（zh-Hans）
QUICK_ENTRY_SERVICES_CARD = "服务菜单要勾选一次"     # 设置页最后一张卡的标题：系统默认不勾选新 App 的服务，要用户去系统设置勾一次
QUICK_ENTRY_SERVICES_STATES = ("已启用", "还没勾选", "只勾了一处")   # 卡片里状态标签的开头（随测试机的系统设置而变，只记录不断言）
MAIN_PANEL_SIZE = (MAIN_PANEL_WIDTH_RANGE, MAIN_PANEL_HEIGHT_RANGE)   # ((宽下限, 宽上限), (高下限, 高上限))
QUICK_ENTRY_SETTINGS_MARKERS = (                   # 设置页「快捷入口」里必须在 AX 树里的文字（zh-Hans）
    "当前版本",                                    # 分区标题
    "quitenote://save?text=",                      # 可复制的地址例子
    "允许其它 App 通过 URL scheme 写入",            # 写入开关
    QUICK_ENTRY_SERVICES_CARD,                     # 「服务菜单要勾选一次」卡片标题（在内容区最下面，见 scroll_services_card_into_view）
)
# 输入框的角色：搜索词自己就含 token，找记录文字时要排掉
TEXT_INPUT_ROLES = ("AXTextField", "AXSearchField", "AXComboBox")


def quick_entry_texts(entries: list[dict], token: str) -> list[str]:
    """面板里提到 token 的文字节点（输入框除外）。返回列表而不是集合：同一条记录出现两次
    （去重失效）时长度会变，集合会把它们并成一条。"""
    return [e["title"] or e["value"] for e in entries
            if e["role"] not in TEXT_INPUT_ROLES and token in (e["title"] + e["value"])]


def quick_entry_log_written(storage_root: Path, marker: str) -> bool:
    """App 自己的诊断日志（<storage_root>/Logs/app-*.log）里有没有这条收件记录。"""
    logs_dir = storage_root / "Logs"
    if not logs_dir.is_dir():
        return False
    return any(marker in path.read_text(errors="replace") for path in sorted(logs_dir.glob("app-*.log")))


def _field_holding(entries: list[dict], token: str) -> dict | None:
    return find_entry(entries, role="AXTextField", value_equals=token)


def clear_search_field(driver: AXDriver, token: str, entries_of=None) -> bool:
    """试一次把值等于 token 的那个输入框清空，返回「找到并写了」。清没清掉不在这里下结论。

    这是收尾动作不是断言。写了之后搜索框可以空得很快又回来：2026-12-06 的实物是 AX 写入后 0.3 秒回读
    已经是空的，几秒后的截图里搜索词还在（SwiftUI 下一轮重绘又把它画了回去）——所以刚写完的回读不可信，
    报告里那句话由 `search_field_clear_outcome` 在收尾之后再读一次决定（账本 ERR-20261206-002 / 011）。

    entries_of：取当前 AX 快照的函数（默认真查；自测传一个返回假节点的）
    """
    box = _field_holding((entries_of or (lambda: collect_window_entries(driver)))(), token)
    if box is None:
        return False
    driver.set_value(box["ref"], "")
    time.sleep(0.3)
    return True


def search_field_clear_outcome(driver: AXDriver, token: str, entries_of=None) -> str:
    """收尾之后回读：搜索框里还有没有这个搜索词 → 给报告用的一句话。"""
    if _field_holding((entries_of or (lambda: collect_window_entries(driver)))(), token) is None:
        return "cleared"
    return "left as is (the field still holds the query)"


def scroll_wheel_at(x: float, y: float, lines: int) -> None:
    """在 (x, y) 处发一次滚轮事件（lines 为负 = 向下滚）。

    冒烟环境里键盘事件到不了应用，滚轮事件到得了（2026-12-06 测试机 lab 实测：每次 -5 行滚 50pt）。
    点要传 CGPoint：传元组 PyObjC 报参数个数不对。
    """
    if Quartz is None:
        raise BlockedError("PyObjC is required on the UI execution Mac")
    point = Quartz.CGPointMake(x, y)
    move = Quartz.CGEventCreateMouseEvent(None, Quartz.kCGEventMouseMoved, point, Quartz.kCGMouseButtonLeft)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, move)
    event = Quartz.CGEventCreateScrollWheelEvent(None, Quartz.kCGScrollEventUnitLine, 1, lines)
    Quartz.CGEventPost(Quartz.kCGHIDEventTap, event)


def scroll_entry_into_view(find, frame_of, viewport, point, scroll=scroll_wheel_at, max_rounds=24, settle=0.35, bottom=None):
    """把一个 AX 元素（连同它下面属于同一条内容的部分）滚进内容区，返回这个元素最后的 frame；滚不进去返回 None。

    只在 AX 树里查到不等于看见：设置页 520x640 的内容区装不下「快捷入口」Tab，最后一张卡在静止时完全在折叠区下面
    （2026-12-06 这张卡上线前没有任何一帧拍到过它）。viewport 是内容区的 (上沿, 下沿)——标题 + Tab 栏在上面、
    footer 在下面，都是不随内容滚动的。
    find()：取当前这个元素的函数（每滚一次重新找一次，SwiftUI 重绘后旧的引用不保证还在）；
    frame_of(entry)：取它的屏幕坐标；scroll(x, y, lines)：发一次滚动。
    bottom()：可选，取同一条内容里最下面那个要看见的元素。元素自己进了内容区不等于整条内容都看得见
    （2026-12-06 lab r6：卡片标题进来就停，状态行和按钮还压在 footer 底下，那一帧只拍到卡片开头）。
    它一直取不到就只按元素自己判断。
    页面滚不动（连续两轮位置不变）就停，按当时的位置下结论，不猜。
    """
    def inside(frame) -> bool:
        return bool(frame) and frame[1] >= viewport[0] and frame[1] + frame[3] <= viewport[1]

    last_top, stalled, foot_seen = None, 0, False
    for _ in range(max_rounds):
        entry = find()
        frame = frame_of(entry) if entry is not None else None
        foot = None
        if frame is not None and bottom is not None:
            foot_entry = bottom()
            if foot_entry is not None:
                foot_seen = True
                foot = frame_of(foot_entry)
        if frame is not None and inside(frame) and (bottom is None or not foot_seen or inside(foot)):
            return frame
        if frame is not None and frame[1] < viewport[0]:
            break                                   # 已经滚过内容区上沿了，再滚也看不见
        if frame is not None and last_top is not None and abs(frame[1] - last_top) < 1:
            stalled += 1
            if stalled >= 2:
                break
        else:
            stalled = 0
        last_top = frame[1] if frame is not None else None
        scroll(point[0], point[1], -8)
        time.sleep(settle)
    return None


def _open_external_url(url: str) -> None:
    """像别的 App / 浏览器那样把 URL 交给 LaunchServices。指定被测 App 的包路径（-a）：
    机器上可能还装着同 bundle id 的旧 Dev 包，不指定的话 `open` 可能把旧包拉起来。"""
    command = ["/usr/bin/open"]
    if app_path_global is not None:
        command += ["-a", str(app_path_global)]
    else:
        command += ["-b", "com.quitenote.app.dev"]
    result = subprocess.run(command + [url], capture_output=True, text=True, timeout=20)
    if result.returncode != 0:
        raise RuntimeError(f"open {url!r} exited {result.returncode}: {result.stderr.strip()}")


def smoke_quick_entry(run: Run, driver: AXDriver) -> str:
    menu_closed = _close_status_menu(driver, "the quitenote:// event would not be delivered")
    dismissed = _dismiss_quick_panels()

    def main_panel():
        return find_panel_frame([w["frame"] for w in driver.windows()]) \
            or find_panel_frame([w["frame"] for w in driver.ax_windows()])

    if main_panel() is None:
        raise RuntimeError(f"main panel not exposed before quick entry; windows={driver.windows()}")
    if quick_entry_texts(_panel_entries_in(MAIN_PANEL_SIZE), QUICK_ENTRY_TOKEN):
        raise RuntimeError(f"{QUICK_ENTRY_TOKEN} is already in the main panel before any URL was sent")
    manifest = json.loads((run.run_dir / "manifest.json").read_text())
    storage_root = Path(manifest["storage_root"])

    # 1. save → the record is in the main panel (AX), the panel is on screen, the app logged it
    _open_external_url(f"quitenote://save?text={QUICK_ENTRY_TOKEN}")
    deadline = time.monotonic() + QUICK_ENTRY_TIMEOUT_SECONDS
    texts: list[str] = []
    while time.monotonic() < deadline:
        texts = quick_entry_texts(_panel_entries_in(MAIN_PANEL_SIZE), QUICK_ENTRY_TOKEN)
        if texts:
            break
        time.sleep(0.15)
    if not texts:
        raise RuntimeError(
            f"quitenote://save: {QUICK_ENTRY_TOKEN} not in the main panel AX tree within "
            f"{QUICK_ENTRY_TIMEOUT_SECONDS:.0f} s; panel nodes: "
            f"{_describe_entries(_panel_entries_in(MAIN_PANEL_SIZE))}")
    panel = main_panel()
    if panel is None:
        raise RuntimeError("quitenote://save: record is in the AX tree but the main panel is not on screen")
    if not quick_entry_log_written(storage_root, QUICK_ENTRY_LOG_MARKER):
        raise RuntimeError(
            f"quitenote://save: record is visible but the app log has no {QUICK_ENTRY_LOG_MARKER!r} line under "
            f"{storage_root / 'Logs'} — it did not arrive through the quick entry path")
    time.sleep(SETTINGS_SETTLE_SECONDS)
    # Count once the card has settled: a card that is still rendering can expose its
    # text nodes one after another, and the duplicate check below compares against this.
    texts = quick_entry_texts(_panel_entries_in(MAIN_PANEL_SIZE), QUICK_ENTRY_TOKEN) or texts
    saved_frame = run.capture("quick-entry-saved")

    # 2. the same URL again is deduplicated: no second card for the same content
    _open_external_url(f"quitenote://save?text={QUICK_ENTRY_TOKEN}")
    again: list[str] = []
    for _ in range(6):          # a transient toast may mention the token for a moment; give it time to leave
        time.sleep(0.5)
        again = quick_entry_texts(_panel_entries_in(MAIN_PANEL_SIZE), QUICK_ENTRY_TOKEN)
        if sorted(again) == sorted(texts):
            break
    if sorted(again) != sorted(texts):
        raise RuntimeError(f"quitenote://save twice: {texts} → {again} text node(s) mention "
                           f"{QUICK_ENTRY_TOKEN}; the duplicate was not deduplicated")

    # 3. search → the query lands in the main panel's search field
    _open_external_url(f"quitenote://search?q={QUICK_ENTRY_TOKEN}")
    field = _wait_panel_texts(
        MAIN_PANEL_SIZE,
        lambda e: e["role"] in TEXT_INPUT_ROLES and e["value"] == QUICK_ENTRY_TOKEN,
        QUICK_ENTRY_TIMEOUT_SECONDS)
    if not field:
        raise RuntimeError(
            f"quitenote://search: no text field in the main panel holds {QUICK_ENTRY_TOKEN!r} within "
            f"{QUICK_ENTRY_TIMEOUT_SECONDS:.0f} s; panel nodes: {_describe_entries(_panel_entries_in(MAIN_PANEL_SIZE))}")
    # Best effort: leave the search box empty for the suites that follow (not an assertion —
    # the filter is transient UI state that dies with the process). 清没清掉以收尾之后的回读为准。
    clear_search_field(driver, QUICK_ENTRY_TOKEN)

    # 4. settings → 「快捷入口」: its markers are visible (read-only; the toggle is not touched)
    _press_status_menu_item("偏好设置")
    tab = None
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        entries = collect_window_entries(driver)
        tab = find_entry(entries, role="AXButton", desc=QUICK_ENTRY_SETTINGS_TAB)
        header = find_entry(entries, role="AXStaticText", value_equals=SETTINGS_OPEN_MARKER)
        if tab is not None and header is not None:
            break
        time.sleep(0.2)
    if tab is None:
        raise RuntimeError(f"settings opened but the {QUICK_ENTRY_SETTINGS_TAB} tab button is not in the AX tree; "
                           f"tree={summarize_entries(entries)}")
    driver.press(tab["ref"])

    def missing_markers(snapshot: list[dict]) -> set[str]:
        texts_in_tree = [e["title"] + e["value"] + e["desc"] for e in snapshot]
        return {marker for marker in QUICK_ENTRY_SETTINGS_MARKERS
                if not any(marker in text for text in texts_in_tree)}

    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        entries = collect_window_entries(driver)
        missing = missing_markers(entries)
        if not missing:
            break
        time.sleep(0.2)
    if missing:
        raise RuntimeError(f"settings tab {QUICK_ENTRY_SETTINGS_TAB} opened but its markers are missing: "
                           f"{sorted(missing)}; tree={summarize_entries(entries)}")
    time.sleep(SETTINGS_SETTLE_SECONDS)
    settings_frame = run.capture("quick-entry-settings")

    # 4b. 「服务菜单要勾选一次」在内容区最下面，静止时看不到：滚到它、拍一张。
    # AX 树里有这个标题只说明它存在；标题和它下面的状态行都落进内容区、截图里看得见才算看见
    # （lab r6 的教训：只看标题，那一帧拍到的是卡片开头，状态行还压在 footer 底下）。
    # 卡里的状态（已启用 / 还没勾选 / 只勾了一处）取决于这台机器的系统设置，只记进报告，不断言。
    def card_bottom():
        # 卡片里最下面要看见的：状态标签；读不到状态（没这个标签）时退到同一行的「打开系统设置」按钮
        for e in collect_window_entries(driver):
            text = str(e.get("value") or e.get("title") or e.get("desc") or "")
            if text.startswith(QUICK_ENTRY_SERVICES_STATES) or (e.get("role") == "AXButton" and "打开系统设置" in text):
                return e
        return None

    card_find = lambda: find_entry(collect_window_entries(driver), value_equals=QUICK_ENTRY_SERVICES_CARD)  # noqa: E731
    card_frame = scroll_entry_into_view(card_find, lambda e: driver.bounding_frame(e["ref"]),
                                        viewport=(panel[1] + 112, panel[1] + panel[3] - 70),
                                        point=(panel[0] + panel[2] / 2, panel[1] + panel[3] * 0.55),
                                        bottom=card_bottom)
    if card_frame is None:
        raise RuntimeError(f"settings tab {QUICK_ENTRY_SETTINGS_TAB}: the {QUICK_ENTRY_SERVICES_CARD!r} card could not be "
                           f"scrolled into the content viewport in {panel[2]:.0f}x{panel[3]:.0f}; tree="
                           f"{summarize_entries(collect_window_entries(driver))}")
    time.sleep(SETTINGS_SETTLE_SECONDS)
    card_texts = [str(e.get("value") or "") for e in collect_window_entries(driver)]
    card_state = next((text for text in card_texts if text.startswith(QUICK_ENTRY_SERVICES_STATES)), "unknown")
    foot_entry = card_bottom()
    foot_frame = driver.bounding_frame(foot_entry["ref"]) if foot_entry is not None else None
    # 状态行（或按钮）的下沿必须也在内容区里，否则那一帧拍不到它
    if foot_entry is not None and not (foot_frame[1] + foot_frame[3] <= panel[1] + panel[3] - 70):
        raise RuntimeError(f"settings tab {QUICK_ENTRY_SETTINGS_TAB}: the {QUICK_ENTRY_SERVICES_CARD!r} status row is still "
                           f"below the content viewport (bottom {foot_frame[1] + foot_frame[3] - panel[1]:.0f}pt from the "
                           f"panel top, viewport ends at {panel[3] - 70:.0f}pt); tree="
                           f"{summarize_entries(collect_window_entries(driver))}")
    services_card_frame = run.capture("quick-entry-services-card")

    close = find_entry(entries, role="AXButton", desc=SETTINGS_CLOSE_DESC)
    if close is None:
        raise RuntimeError("settings close button (chevron left) not found")
    driver.press(close["ref"])
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline and settings_overlay_present(collect_window_entries(driver)):
        time.sleep(0.2)
    if settings_overlay_present(collect_window_entries(driver)):
        raise RuntimeError("settings overlay still visible after close")
    time.sleep(SETTINGS_SETTLE_SECONDS)
    search_cleared = search_field_clear_outcome(driver, QUICK_ENTRY_TOKEN)
    return (f"quitenote://save → {QUICK_ENTRY_TOKEN} in the main panel AX tree ({len(texts)} text node(s)), "
            f"panel {int(panel[2])}x{int(panel[3])} on screen, app log has {QUICK_ENTRY_LOG_MARKER!r}; "
            f"same URL again → the same {len(texts)} text node(s) (deduplicated); "
            f"quitenote://search → query in the main search field ({search_cleared}); "
            f"settings tab {QUICK_ENTRY_SETTINGS_TAB} shows {len(QUICK_ENTRY_SETTINGS_MARKERS)} markers, closed; "
            f"{QUICK_ENTRY_SERVICES_CARD} card scrolled into view (title y={card_frame[1] - panel[1]:.0f}pt, "
            f"status row bottom y={(foot_frame[1] + foot_frame[3] - panel[1]) if foot_frame else float('nan'):.0f}pt from the panel top), "
            f"status tag on this machine: {card_state}"
            + ("; closed the status menu an earlier case left open" if menu_closed else "")
            + (f"; saved-frame={saved_frame}" if saved_frame else "")
            + (f"; settings-frame={settings_frame}" if settings_frame else "")
            + (f"; services-card-frame={services_card_frame}" if services_card_frame else "")
            + (f" (dismissed quick panels first: {dismissed})" if dismissed else ""))


# ---------------------------------------------------------------------------
# Sidebar hover labels (SidebarHoverLabel, 2026-12-05). The seven type icons
# in the left column explain themselves while the pointer rests on them: a
# self-drawn card to the right of the icon with the type name, where these
# records come from, and what clicking does.
# ---------------------------------------------------------------------------

SIDEBAR_WIDTH_PT = 64
# (evidence key, AXDescription of the button, type name, where the records come
# from) top to bottom. Copy must match zh-Hans Localizable.strings. The button
# label is 筛选<name> (取消筛选<name> while that filter is on) — deliberately not
# the bare type name, which would collide with the 截图 / 文件 settings tabs.
SIDEBAR_HOVER_LABELS = (
    ("text", "筛选纯文本", "纯文本", "复制过的文字"),
    ("link", "筛选链接", "链接", "复制过的网址"),
    ("image", "筛选照片", "照片", "复制过的图片"),
    ("screenshot", "筛选截图", "截图", "用截图工具截的图"),
    ("file", "筛选文件", "文件", "复制或拖进来的文件"),
    ("folder", "筛选文件夹", "文件夹", "拖进面板的文件夹"),
    ("note", "筛选便签", "便签", "手动新建的便签"),
)
SIDEBAR_HOVER_UNFILTERED_HINT = "点击只看这一类"
SIDEBAR_HOVER_ROW_SLACK_PT = 34       # label text may sit this far above/below the icon
SIDEBAR_HOVER_SETTLE_SECONDS = 0.6    # hover spring (0.3s response) has settled
SIDEBAR_HOVER_PARK_X = 40             # neutral wallpaper spot at the left edge (same as _dismiss_quick_panels)
# Text + border of the painted card cover well over a thousand samples; a card
# that is in the AX tree but hidden behind the content column leaves ~0.
SIDEBAR_HOVER_MIN_CHANGED_SAMPLES = 200


def sidebar_hover_label_problems(entries, panel, button_frame, texts):
    """Why the hover card of this sidebar button does not count as shown (empty = shown).

    Every expected text must be an AXStaticText in the tree (the card is
    accessibilityHidden while not hovered, so presence == hover state) and it
    must sit right of the sidebar column, on the button's row — a node parked
    somewhere else is a layout bug, not a label.
    """
    left_edge = panel[0] + SIDEBAR_WIDTH_PT
    row_top = button_frame[1] - SIDEBAR_HOVER_ROW_SLACK_PT
    row_bottom = button_frame[1] + button_frame[3] + SIDEBAR_HOVER_ROW_SLACK_PT
    problems = []
    for text in texts:
        candidates = [e for e in (entries or []) if e.get("role") == "AXStaticText"
                      and text in (e.get("title"), e.get("value"))]
        if not candidates:
            problems.append(f"{text!r} 不在 AX 树里")
            continue
        placed = [e for e in candidates if e.get("frame")
                  and e["frame"][0] >= left_edge
                  and row_top <= e["frame"][1] + e["frame"][3] / 2 <= row_bottom]
        if not placed:
            problems.append(f"{text!r} 位置不对：frames={[e.get('frame') for e in candidates]}"
                            f"（应在左侧栏右缘 x≥{left_edge:.0f} 之外、y {row_top:.0f}-{row_bottom:.0f} 之间）")
    return problems


def row_frame(point):
    """Square frame around a hover point, for the label's row tolerance."""
    x, y = point
    return [x - 10.0, y - 10.0, 20.0, 20.0]


def sidebar_filter_geometry(button_frame, panel):
    """(hover point, inside the sidebar column) for a sidebar filter button.

    The icon sits on the sidebar's horizontal centre; the button's AX frame may
    also cover the hover card to its right (even unhovered), so its own centre
    is not the icon and must not be the hover target.
    """
    bx, by, bw, bh = button_frame
    center_y = by + bh / 2
    inside = (panel[0] <= bx < panel[0] + SIDEBAR_WIDTH_PT
              and panel[1] < center_y < panel[1] + panel[3])
    return (panel[0] + SIDEBAR_WIDTH_PT / 2.0, center_y), inside


def frame_is_full_display(path: Path, display_size) -> bool:
    """Is this PNG the whole main display (screencapture -x)? An app-rendered
    window frame has a completely different aspect ratio and no screen origin."""
    from PIL import Image
    with Image.open(path) as image:
        width, height = image.size
    display_width, display_height = display_size
    return abs(width / height - display_width / display_height) < 0.02


def changed_samples(before: Path, after: Path, rect, scale: float,
                    threshold: int = 12, step: int = 2) -> int:
    """Sampled pixels inside rect (points, screen coordinates) that differ
    between two full-display shots.

    Any channel differing by more than threshold counts: on this dark UI a card
    is only ~15 levels lighter than the panel, which a luminance diff would
    mostly throw away.
    """
    try:
        from PIL import Image, ImageChops
    except ImportError as exc:
        raise BlockedError(f"Pillow unavailable for sidebar pixel checks: {exc}")
    left = Image.open(before).convert("RGB")
    right = Image.open(after).convert("RGB")
    if left.size != right.size:
        raise RuntimeError(f"frame size mismatch: {left.size} vs {right.size}")
    red, green, blue = ImageChops.difference(left, right).split()
    strongest = ImageChops.lighter(ImageChops.lighter(red, green), blue)
    x0, y0, x1, y1 = (int(round(value * scale)) for value in rect)
    x0, y0 = max(0, x0), max(0, y0)
    x1, y1 = min(strongest.width, x1), min(strongest.height, y1)
    changed = strongest.load()
    return sum(1 for y in range(y0, y1, step) for x in range(x0, x1, step)
               if changed[x, y] > threshold)


def crop_to_panel(path: Path, panel, scale: float, display_size, margin_pt: int = 24) -> bool:
    """Crop a full-display shot in place to the main panel's neighbourhood: an
    order of magnitude smaller in the artifact, and the hover card's text stays
    legible in the evidence gallery. Leaves other frame kinds untouched."""
    if not frame_is_full_display(path, display_size):
        return False
    from PIL import Image
    with Image.open(path) as image:
        image.load()
        crop = image.convert("RGB").crop((
            max(0, int((panel[0] - margin_pt) * scale)),
            max(0, int((panel[1] - margin_pt) * scale)),
            min(image.width, int((panel[0] + panel[2] + margin_pt) * scale)),
            min(image.height, int((panel[1] + panel[3] + margin_pt) * scale)),
        ))
    crop.save(path)
    return True


def _cursor_position():
    """Real pointer position in screen points, or None when Quartz cannot tell."""
    try:
        from Quartz import CGEventCreate, CGEventGetLocation
        location = CGEventGetLocation(CGEventCreate(None))
        return float(location.x), float(location.y)
    except Exception:
        return None

# ---------------------------------------------------------------------------
# shortcuts-actions（套件 1.9.0 / 1.10.0 加了服务菜单这一半）：原生「快捷指令」动作 + 系统「服务」菜单的声明，系统认不认。
#
# 不操作界面，用系统自己的信号（2026-12-05 在 xyz-mac macOS 13.7.8 上实测定下来的）：
# linkd 只在 LaunchServices 报「装了 / 换了包」时才去读包里的 App Intents 元数据，读到就记
# `Found static metadata file` + `Registering … in the metadata store`。没有元数据的包这两行都不会出现。
#
# 为什么要换一个 bundle id 再登记：linkd 是按 **bundle id** 找包的，机器上只要登记过同 id 的另一个带元数据的副本
# （旧 CI 产物、~/Applications 里的旧 Dev 包），对不带元数据的包登记它也会去读那个副本、照样记这两行——
# 2026-12-05 实测红证时就是这样假绿的。所以把被测包拷一份到缓存目录，改成专用的一次性 bundle id、临时签名，
# 对这份拷贝 `lsregister -f`：这是一个全新的 id，linkd 只可能读到这份拷贝自己的元数据。用完注销、删掉。
# 对已经登记过的包 `open -a` 不会再触发 linkd（实测 64 秒 0 行），所以必须是 `lsregister -f`。
# 「快捷指令」App 的结果区是 Catalyst，辅助功能读不到大部分内容，驱动它不如这条稳；真路径（「快捷指令」里搜到
# 三个动作）是一次性探针（~/.agents/projects/quite-note/e2e-sticky/batch2_native_probe.py），不进套件。
# ---------------------------------------------------------------------------
SHORTCUTS_ACTIONS_TIMEOUT_SECONDS = 60.0
SHORTCUTS_ACTIONS_LINKD_MARKERS = ("Found static metadata file", "Registering")   # 两条都要有
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
SHORTCUTS_ACTIONS_PROBE_ID = "com.quitenote.app.dev.appintents-probe"     # 只给这个用例用，固定值：不在 linkd 里越积越多

# 服务菜单这一半（2026-12-05 从原型 5c17772 移植）：`pbs -read_bundle <包>`——系统服务管理器自己读这个包的 NSServices。
# 只证明「系统认这份声明」，**不证明**任何 App 的「服务」子菜单里真的出现、点了真的存进去（真路径在原型里就没验证通过，
# 见那次提交说明）。不依赖包放在哪、LaunchServices 认不认，所以读被测包本身，不用探针拷贝。
# `pbs -dump` 是按 bundle id 去重的缓存，机器上还有同 id 的旧 Dev 包时列出来的可能是别的副本，所以只记不断言。
# 只用 `pbs -flush` 不够：刚解出来的新包 flush 完 67 秒都不在 dump 里，`-update` 之后才有。
SERVICES_MENU_TITLE = "存入 Quite Note"                       # Info.plist NSServices → NSMenuItem default（zh-Hans）
SERVICES_MENU_MESSAGE = "saveSelectionToQuiteNote"           # NSServices → NSMessage（AppDelegate 里的接收方法）
PBS = "/System/Library/CoreServices/pbs"


def shortcuts_actions_linkd_lines(since_wall: str) -> tuple[list[str], str]:
    """linkd 从 since_wall 起的日志（去掉 LS 的查节点噪音）。返回 (有效行, 命令 + 原始尾部)。"""
    command = ["/usr/bin/log", "show", "--start", since_wall, "--info", "--style", "compact",
               "--predicate", 'process == "linkd"']
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=180)
        raw = re.sub(r"\x1b\[[0-9;]*m", "", done.stdout)
        detail = f"$ {' '.join(command)} → exit {done.returncode}\n{raw[-6000:]}"
    except (OSError, subprocess.SubprocessError) as exc:
        return [], f"$ {' '.join(command)} → failed: {exc!r}"
    lines = [line for line in raw.splitlines()
             if line.strip() and not line.startswith("Timestamp") and "_LSBundleCopyOrCheckNode" not in line]
    return lines, detail


def shortcuts_actions_linkd_missing(lines: list[str]) -> list[str]:
    """linkd 日志里缺哪些登记标记（空 = 齐了）。纯函数，test_evidence 拿真日志和已知坏样本盯它。"""
    return [marker for marker in SHORTCUTS_ACTIONS_LINKD_MARKERS if not any(marker in line for line in lines)]


def shortcuts_actions_pbs_output(app_path: Path) -> tuple[str, str, str]:
    """(read_bundle 的输出, dump 的输出, 跑过的命令)。-update 让 pbs 重扫已装应用，-dump 才有新解出来的包。"""
    read = subprocess.run([PBS, "-read_bundle", str(app_path)], capture_output=True, text=True, timeout=120)
    subprocess.run([PBS, "-update"], capture_output=True, text=True, timeout=120)
    time.sleep(3)
    subprocess.run([PBS, "-flush"], capture_output=True, text=True, timeout=60)
    time.sleep(2)
    dump = subprocess.run([PBS, "-dump"], capture_output=True, text=True, timeout=120)
    commands = (f"$ {PBS} -read_bundle {app_path} → exit {read.returncode}; "
                f"$ {PBS} -update; -flush; $ {PBS} -dump → exit {dump.returncode}")
    return read.stdout + read.stderr, dump.stdout + dump.stderr, commands


def shortcuts_actions_pbs_lists_service(read_output: str) -> bool:
    """`pbs -read_bundle` 的输出里有没有这条服务。pbs 可能把中文印成反斜杠 U 转义，也可能原样印（都实测到过）。
    纯函数，test_evidence 拿真输出和已知坏样本盯它。"""
    text = read_output.replace("\\U5b58\\U5165", "存入")
    return SERVICES_MENU_MESSAGE in text and SERVICES_MENU_TITLE in text


def shortcuts_actions_probe_dir() -> Path:
    """探针拷贝的落脚目录（固定路径：id 是固定的，会复用，所以每轮开头先清上一轮的残留）。"""
    return Path.home() / "Library" / "Caches" / "quitenote-appintents-probe"


def shortcuts_actions_forget_probe(copy: Path) -> int:
    """注销这份探针拷贝并删掉它的目录（注销不了也照样删；返回 lsregister 的退出码）。"""
    import shutil
    unregistered = subprocess.run([LSREGISTER, "-u", str(copy)], capture_output=True, text=True, timeout=60)
    shutil.rmtree(shortcuts_actions_probe_dir(), ignore_errors=True)
    return unregistered.returncode


def shortcuts_actions_probe_copy(app_path: Path) -> tuple[Path, list[str]]:
    """被测包的一份拷贝，bundle id 换成专用的那个、临时签名。返回 (拷贝路径, 跑过的命令)。元数据原样带着。

    中途失败（拷贝非零、codesign 非零）直接抛 RuntimeError，半成品目录留给调用方的 finally 清。"""
    import plistlib
    import shutil
    probe_dir = shortcuts_actions_probe_dir()
    if probe_dir.exists():
        shutil.rmtree(probe_dir)
    probe_dir.mkdir(parents=True)
    copy = probe_dir / app_path.name
    commands = []
    done = subprocess.run(["/usr/bin/ditto", str(app_path), str(copy)], capture_output=True, text=True, timeout=120)
    commands.append(f"$ ditto {app_path} {copy} → exit {done.returncode} {done.stderr.strip()[:200]}")
    if done.returncode != 0:
        raise RuntimeError(f"cannot copy the bundle under test to the probe directory: {commands[-1]}")
    info_path = copy / "Contents" / "Info.plist"
    with open(info_path, "rb") as handle:
        info = plistlib.load(handle)
    info["CFBundleIdentifier"] = SHORTCUTS_ACTIONS_PROBE_ID
    with open(info_path, "wb") as handle:
        plistlib.dump(info, handle)
    done = subprocess.run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(copy)],
                          capture_output=True, text=True, timeout=120)
    commands.append(f"$ codesign --force --deep --sign - {copy} → exit {done.returncode} {done.stderr.strip()[:200]}")
    if done.returncode != 0:
        raise RuntimeError(f"cannot ad-hoc sign the probe copy: {commands[-1]}")
    return copy, commands


def smoke_shortcuts_actions(run: Run, driver: AXDriver) -> str:
    """系统认不认包里的「快捷指令」动作（判据见上方模块注释）。不操作界面。

    残留与清理：探针目录 ~/Library/Caches/quitenote-appintents-probe/ 和那条 lsregister 登记在正常路径 /
    失败路径都会由 finally 注销、删掉；只有 CI 被超时硬杀（SIGKILL）时才会留下。留下的后果是下一轮开头
    会被先注销、删掉，不累积。手工清理（在测试机上）：
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" \
            -u "$HOME/Library/Caches/quitenote-appintents-probe/Quite Note Dev.app"
        rm -rf "$HOME/Library/Caches/quitenote-appintents-probe"
    判据的边界：linkd 日志里登记的 bundle id 是 <private>，两条标记不绑定探针 id——空闲的测试机 60 秒窗口里
    若有别的 App Intents 应用被登记，会假绿。两条标记都要求至少一行（found >= 1 且 registering >= 1），
    没有更紧的信号可用。
    """
    if app_path_global is None:
        raise BlockedError("shortcuts-actions needs --app-path (the Dev bundle under test)")
    app_path = Path(app_path_global)
    copy = shortcuts_actions_probe_dir() / app_path.name     # 拷贝之前就定下来：拷贝中途失败时 finally 也有路径可清
    setup: list[str] = []
    try:
        # 上一轮被硬杀留下的同 id 拷贝（id 固定会复用）：先注销、删掉，再建这一轮的
        if copy.exists():
            shortcuts_actions_forget_probe(copy)
        copy, setup = shortcuts_actions_probe_copy(app_path)
        # 让 LaunchServices 报一次「装了这个包」，再看 linkd 有没有读包里的元数据（异步，轮询）
        since_wall = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        registered = subprocess.run([LSREGISTER, "-f", str(copy)], capture_output=True, text=True, timeout=60)
        deadline = time.monotonic() + SHORTCUTS_ACTIONS_TIMEOUT_SECONDS
        lines: list[str] = []
        while True:
            time.sleep(4)
            lines, linkd_detail = shortcuts_actions_linkd_lines(since_wall)
            if not shortcuts_actions_linkd_missing(lines) or time.monotonic() > deadline:
                break
    finally:
        unregistered_returncode = shortcuts_actions_forget_probe(copy)
    (run.run_dir / "shortcuts-actions-linkd.txt").write_text(
        "\n".join(setup) + f"\n$ {LSREGISTER} -f {copy} → exit {registered.returncode} {registered.stderr.strip()[:300]}"
        f"\n$ {LSREGISTER} -u {copy} → exit {unregistered_returncode}\n{linkd_detail}", encoding="utf-8")
    missing = shortcuts_actions_linkd_missing(lines)
    if missing:
        raise RuntimeError(
            f"Shortcuts actions: after `lsregister -f` of a copy of {app_path} (bundle id {SHORTCUTS_ACTIONS_PROBE_ID}) linkd "
            f"never logged {missing} within {SHORTCUTS_ACTIONS_TIMEOUT_SECONDS:.0f} s (exit {registered.returncode}) — the system "
            f"did not ingest the App Intents metadata in this bundle; setup={setup}; linkd lines={len(lines)}; "
            f"raw: {linkd_detail[-2500:]}")
    # 服务菜单：系统服务管理器读**被测包本身**的 NSServices，要列出「存入 Quite Note」。
    # 在快捷指令那半之后（那半失败就先报那半的；顺序别挪到前面——上面的 finally 要先清掉探针拷贝）
    read_output, dump_output, pbs_commands = shortcuts_actions_pbs_output(app_path)
    (run.run_dir / "shortcuts-actions-pbs.txt").write_text(
        f"{pbs_commands}\n--- read_bundle\n{read_output}\n--- dump\n{dump_output}", encoding="utf-8")
    if not shortcuts_actions_pbs_lists_service(read_output):
        raise RuntimeError(
            f"Services menu: `pbs -read_bundle` does not list {SERVICES_MENU_TITLE!r} ({SERVICES_MENU_MESSAGE}) for "
            f"{app_path}; {pbs_commands}; raw: {read_output[-2000:]}")
    dump_count = dump_output.count(SERVICES_MENU_MESSAGE)

    found = [line for line in lines if "Found static metadata file" in line]
    registering = [line for line in lines if "Registering" in line and "metadata store" in line]
    return (f"lsregister -f (probe copy, {SHORTCUTS_ACTIONS_PROBE_ID}) → linkd: {len(found)} × 'Found static metadata file', "
            f"{len(registering)} × 'Registering … in the metadata store' ({len(lines)} linkd line(s) since {since_wall}); "
            f"raw in shortcuts-actions-linkd.txt; "
            f"pbs -read_bundle lists {SERVICES_MENU_TITLE!r} ({SERVICES_MENU_MESSAGE}); "
            f"pbs -dump after -update has {dump_count} entry for it (recorded, not asserted: the dump is de-duplicated by "
            f"bundle id and an older Dev copy may be listed instead)")



def _move_cursor(lx: float, ly: float) -> None:
    """Move the real pointer to (lx, ly) in points without clicking, then read
    it back from the window server: every hover assertion depends on it
    actually resting there. cliclick (a plain warp) is the fallback."""
    k = _cua_px_per_pt()
    out = _cua_call("move_cursor", json.dumps({
        "scope": "desktop", "delivery_mode": "foreground",
        "x": round(lx * k), "y": round(ly * k)}))
    time.sleep(0.2)
    position = _cursor_position()
    if "error" in out or "pending" in out or position is None \
            or abs(position[0] - lx) > 3 or abs(position[1] - ly) > 3:
        subprocess.run(["/usr/local/bin/cliclick", f"m:{round(lx)},{round(ly)}"], check=False, timeout=10,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.2)
        position = _cursor_position()
    if position is not None and (abs(position[0] - lx) > 3 or abs(position[1] - ly) > 3):
        raise RuntimeError(f"pointer did not reach ({lx:.0f},{ly:.0f}); read back {position}; cua said: {out.strip()[:160]}")


def _status_menu_open(driver: AXDriver) -> bool:
    children = driver.attribute("AXChildren") or []
    if not children:
        return False
    items = driver.attribute("AXChildren", children[-1]) or []
    if not items:
        return False
    return bool(driver.attribute("AXChildren", items[0]) or [])


def _close_status_menu(driver: AXDriver, reason: str) -> bool:
    """状态菜单开着就点一下空桌面把它收掉；返回「刚才是不是开着」。

    launch 常把状态菜单留着。开着的时候交给 App 的 quitenote:// 地址不会送达：2026-12-06 单独跑
    launch + quick-entry（lab r5），截图里菜单开着、等满 6 秒主面板里没有记录、App 日志没有收件行；
    全量顺序里前面的用例点过空桌面，所以只有单独跑才撞得上。
    """
    if not _status_menu_open(driver):
        return False
    _, height = _main_display_size()
    _click_overlay(SIDEBAR_HOVER_PARK_X, height / 2.0)
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline and _status_menu_open(driver):
        time.sleep(0.2)
    if _status_menu_open(driver):
        raise RuntimeError(f"status menu stays open after the desktop click; {reason}")
    return True


def _check_sidebar_hover_labels(run: Run, driver: AXDriver, panel) -> str:
    """Rest the real pointer on each of the seven sidebar type icons in turn.

    Three layers, because any one alone can pass while nothing is visible:
    1. AX — name, origin line and click hint are in the tree (the card is
       accessibilityHidden while unhovered, so presence is the hover state);
    2. position — all three sit right of the sidebar column on that button's row;
    3. pixels — in the full-display shot the strip right of the icon differs
       from the parked-pointer baseline: a node that is hidden behind the
       content column or clipped away is still in the AX tree.
    Finally park the pointer again and require the texts to leave the tree.
    """
    assert driver_global is not None
    caffeinate()
    width, height = _main_display_size()
    # While the status menu is open its tracking loop swallows hover events,
    # and launch often leaves it open. Clicking the neutral desktop spot closes
    # it — and leaves the Dev app in the background, which is exactly how the
    # panel is used for real (hovered while another app is frontmost).
    _click_overlay(SIDEBAR_HOVER_PARK_X, height / 2.0)
    deadline = time.monotonic() + 3
    while time.monotonic() < deadline and _status_menu_open(driver):
        time.sleep(0.2)
    if _status_menu_open(driver):
        raise RuntimeError("status menu stays open after the desktop click; hover events would be swallowed")

    entries = collect_window_entries(driver)
    buttons = []
    for key, button_desc, name, description in SIDEBAR_HOVER_LABELS:
        button = (find_entry(entries, role="AXButton", desc=button_desc)
                  or find_entry(entries, role="AXButton", title=button_desc))
        if button is None or not button.get("frame"):
            raise RuntimeError(f"sidebar filter button {button_desc!r} not in AX tree; "
                               f"tree={summarize_entries(entries, 60)}")
        point, inside = sidebar_filter_geometry(button["frame"], panel)
        if not inside:
            raise RuntimeError(f"sidebar filter button {button_desc!r} is not inside the left column: "
                               f"frame={button['frame']} panel={panel}")
        buttons.append((key, button_desc, name, description, point))

    _move_cursor(SIDEBAR_HOVER_PARK_X, height / 2.0)
    time.sleep(SIDEBAR_HOVER_SETTLE_SECONDS)
    rest_rel = run.capture("flash-notes-sidebar-hover-rest")
    rest_path = run.run_dir / rest_rel if rest_rel else None
    rest_is_display = bool(rest_rel) and frame_is_full_display(rest_path, (width, height))
    scale = 0.0
    if rest_is_display:
        from PIL import Image
        with Image.open(rest_path) as image:
            scale = image.width / width

    measured = []
    shots = [Path(rest_rel).name] if rest_rel else []
    for key, button_desc, name, description, point in buttons:
        _move_cursor(*point)
        texts = (name, description, SIDEBAR_HOVER_UNFILTERED_HINT)
        problems = ["not polled yet"]
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            current = collect_window_entries(driver)
            problems = sidebar_hover_label_problems(current, panel, row_frame(point), texts)
            if not problems:
                break
            time.sleep(0.15)
        if problems:
            raise RuntimeError(f"hovering {button_desc!r}: {'; '.join(problems)}; "
                               f"tree={summarize_entries(current, 60)}")
        time.sleep(SIDEBAR_HOVER_SETTLE_SECONDS)
        shot_rel = run.capture(f"flash-notes-sidebar-hover-{key}")
        if not shot_rel:
            raise RuntimeError(f"hover shot for {button_desc!r} was not captured")
        shot_path = run.run_dir / shot_rel
        shots.append(Path(shot_rel).name)
        if rest_is_display and frame_is_full_display(shot_path, (width, height)):
            strip = (panel[0] + SIDEBAR_WIDTH_PT + 2, point[1] - SIDEBAR_HOVER_ROW_SLACK_PT,
                     panel[0] + panel[2], point[1] + SIDEBAR_HOVER_ROW_SLACK_PT)
            samples = changed_samples(rest_path, shot_path, strip, scale)
            if samples < SIDEBAR_HOVER_MIN_CHANGED_SAMPLES:
                raise RuntimeError(f"hovering {button_desc!r}: AX has the card but the strip right of the icon "
                                   f"changed only {samples} samples (< {SIDEBAR_HOVER_MIN_CHANGED_SAMPLES}); "
                                   f"shot={shot_rel}")
            measured.append(f"{key}={samples}")
            crop_to_panel(shot_path, panel, scale, display_size=(width, height))
    if rest_is_display:
        crop_to_panel(rest_path, panel, scale, display_size=(width, height))

    _move_cursor(SIDEBAR_HOVER_PARK_X, height / 2.0)
    # The origin lines only exist on the cards, so they cannot be confused with
    # a type label somewhere else in the panel.
    deadline = time.monotonic() + 3
    lingering = []
    while time.monotonic() < deadline:
        current = collect_window_entries(driver)
        lingering = [description for _, _, _, description, _ in buttons
                     if find_entry(current, role="AXStaticText", value_equals=description)]
        if not lingering:
            break
        time.sleep(0.15)
    else:
        raise RuntimeError(f"hover cards still in the AX tree after parking the pointer: {lingering}")

    detail = (f"sidebar hover cards shown for {len(buttons)}/{len(SIDEBAR_HOVER_LABELS)} types "
              f"(AX + position + pixels: {' '.join(measured) if measured else 'pixel check skipped: frames are not full-display shots'})")
    return detail + f"; hover-shots={','.join(shots)}"


def smoke_devcore(run: Run, driver: AXDriver) -> str:
    validate_storage(run)
    return "DevCore storage isolation available"


def smoke_cleanup(run: Run, driver: AXDriver) -> str:
    return assert_production_process_untouched()


# ---------------------------------------------------------------------------
# Screenshot toolbar edge-layout regression (added 2026-10-21 with the
# ScreenshotToolbarLayout rewrite). All assertions are pixel-level: the
# overlay renders at screenSaver level and is not reachable through AX.
# ---------------------------------------------------------------------------

def _overlay_window_count(pid: int) -> int:
    from Quartz import CGWindowListCopyWindowInfo, kCGWindowListOptionOnScreenOnly, kCGNullWindowID
    windows = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)
    return sum(1 for w in windows if w.get("kCGWindowOwnerPID") == pid and w.get("kCGWindowLayer", 0) >= 1000)


def _main_display_size() -> tuple[float, float]:
    from Quartz import CGMainDisplayID, CGDisplayBounds
    bounds = CGDisplayBounds(CGMainDisplayID())
    return bounds.size.width, bounds.size.height


def caffeinate(t=25):
    subprocess.Popen(["caffeinate", "-u", "-d", "-t", str(t)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.0)


def _cua_call(tool: str, args: str) -> str:
    result = subprocess.run(
        ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "call", tool, args],
        check=False,
        timeout=30,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    return result.stdout


def _mouse_click(x: float, y: float) -> None:
    # cua 的 desktop click 带真实指针路径（hover 前置），SwiftUI 按钮可可靠响应；
    # 坐标为截图像素（×px/pt 因子）
    pt = 1366 / 1440
    out = _cua_call("click", (
        f'{{"scope":"desktop","delivery_mode":"foreground",'
        f'"x":{round(x * pt)},"y":{round(y * pt)}}}'))
    if "error" in out or "pending" in out:
        raise RuntimeError(f"cua click failed at ({x:.0f},{y:.0f}): {out.strip()[:160]}")
    time.sleep(0.9)


def _mouse_drag(x1: float, y1: float, x2: float, y2: float) -> None:
    # cliclick 逻辑 pt 拖拽（此前"进不了 overlay"的结论采集于锁屏状态，作废）
    steps = 12
    cmds = [f"dd:{round(x1)},{round(y1)}"]
    for i in range(1, steps + 1):
        t = i / steps
        cmds.append(f"dm:{round(x1 + (x2 - x1) * t)},{round(y1 + (y2 - y1) * t)}")
        time.sleep(0.03)
    cmds.append(f"du:{round(x2)},{round(y2)}")
    subprocess.run(["/usr/local/bin/cliclick", *cmds], check=False, timeout=30,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.0)


def _press_escape() -> None:
    # cliclick's keyboard synthesis is TCC-granted on the dedicated test Mac
    # (/usr/local/bin/cliclick); raw CGEventPost from the runner session is not.
    cliclick = "/usr/local/bin/cliclick"
    if os.path.exists(cliclick):
        subprocess.run([cliclick, "kp:esc"], check=False, timeout=10,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        from Quartz import (
            CGEventCreateKeyboardEvent, CGEventPost, CGEventSourceCreate,
            kCGEventSourceStateHIDSystemState,
        )
        source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState)
        for key_down in (True, False):
            CGEventPost(kCGEventSourceStateHIDSystemState, CGEventCreateKeyboardEvent(source, 53, key_down))
            time.sleep(0.05)
    time.sleep(0.5)


def _capture_main_display(run: Run, name: str) -> Path:
    """Snapshot through the Dev app's own UIEvidenceCaptureService request queue.

    The app holds the Screen Recording grant on the test Mac (stable, granted
    once in System Settings); its service captures its highest-level window —
    the screenSaver screenshot overlay, which covers the full display — by
    window ID via CGWindowListCreateImage. Neither the runner session nor the
    CuaDriver daemon are reliable capture paths there (periodic re-consent
    kicks them off). Stems must be frame--prefixed and must not contain
    clipboard/launcher, which key the service's window choice.
    """
    # 显示器睡眠会让一切截屏 API 失效（2026-10-21 实锤）；先唤醒再走 cua
    subprocess.Popen(["caffeinate", "-u", "-t", "20"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(1.5)
    path = run.run_dir / "screenshots" / f"{name}.png"
    path.parent.mkdir(parents=True, exist_ok=True)
    completed = subprocess.run(
        ["/Applications/CuaDriver.app/Contents/MacOS/cua-driver", "call",
         "get_desktop_state", "--screenshot-out-file", str(path)],
        check=False, timeout=45, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True)
    if completed.returncode != 0 or not path.exists() or path.stat().st_size == 0:
        raise RuntimeError(f"cua capture failed rc={completed.returncode} {completed.stderr.strip()[:120]}")
    return path


def _find_toolbar_buttons(capture: Path, display_width: float, y_lo: float, y_hi: float,
                          row_y: float | None = None) -> dict:
    """Locate the record (red) and selected-group (blue) toolbar buttons via
    feature-color clustering inside the y band. Returns {"red": (cx, cy), "blue": (cx, cy)}
    in display points; missing colors are omitted.

    row_y: when given, red clusters are restricted to this row (±15pt) — the
    toolbar row is already known from the blue cluster, and unrelated red UI
    elsewhere on screen (notification badges etc.) must not win."""
    try:
        from PIL import Image
    except ImportError as exc:
        raise BlockedError(f"Pillow unavailable for toolbar pixel checks: {exc}")

    image = Image.open(capture).convert("RGB")
    width, height = image.size
    scale = width / display_width
    pixels = image.load()

    def classify(r: float, g: float, b: float):
        if r > 170 and 40 < g < 130 and b < 110:
            return "red"     # record button gradient (themeRed500)
        if r < 80 and 90 < g < 150 and b > 170:
            return "blue"    # selected group button highlight (~49,109,200)
        return None

    cells = {}
    for y in range(int(y_lo * scale), min(int(y_hi * scale), height), 2):
        for x in range(0, width, 2):
            color = classify(*pixels[x, y])
            if color:
                cells.setdefault((x // 34, y // 34), []).append((x, y, color))

    # 按颜色独立聚类：相邻的不同色按钮（如红录制紧挨蓝保存）不能连坐成
    # 巨型混合簇被宽度过滤整簇拒掉（2026-10-21 实锤：红钮被隔壁蓝钮吞掉）。
    found = {}
    dbg = []
    for color in ("blue", "red"):
        color_cells = {k: v for k, v in cells.items() if all(p[2] == color for p in v)}
        visited = set()
        for key in list(color_cells):
            if key in visited:
                continue
            stack, group = [key], []
            while stack:
                current = stack.pop()
                if current in visited or current not in color_cells:
                    continue
                visited.add(current)
                group += color_cells[current]
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1):
                        stack.append((current[0] + dx, current[1] + dy))
            xs = [p[0] for p in group]
            ys = [p[1] for p in group]
            cluster_width = (max(xs) - min(xs)) / scale
            info = f"{color} @{key} n={len(group)} w={cluster_width:.1f}pt x[{min(xs)/scale:.0f},{max(xs)/scale:.0f}]"
            if len(group) < 25:
                dbg.append(info + " REJECT:too-few"); continue
            if not 18 <= cluster_width <= 50:
                dbg.append(info + " REJECT:width"); continue
            position = ((min(xs) + max(xs)) / 2 / scale, (min(ys) + max(ys)) / 2 / scale)
            if color == "red" and row_y is not None and abs(position[1] - row_y) > 15:
                dbg.append(info + f" REJECT:row(y={position[1]:.0f} vs {row_y:.0f})"); continue
            dbg.append(info + " KEEP")
            # Keep the leftmost cluster per color within the toolbar row.
            if color not in found or position[0] < found[color][0]:
                found[color] = position
    try:
        with open("/tmp/qn-manual/tb_debug.txt", "w") as f:
            f.write("\n".join(dbg))
    except Exception:
        pass
    return found


def _diff_region(capture_before: Path, capture_after: Path, display_width: float, y_above: float):
    """Bounding box (display points) of changed pixels above y_above — used to
    detect the sub-toolbar floating above the main toolbar."""
    try:
        from PIL import Image, ImageChops
    except ImportError as exc:
        raise BlockedError(f"Pillow unavailable for toolbar diff checks: {exc}")

    before = Image.open(capture_before).convert("RGB")
    after = Image.open(capture_after).convert("RGB")
    diff = ImageChops.difference(before, after).convert("L")
    width, height = after.size
    scale = width / display_width
    changed = diff.load()
    xs, ys = [], []
    for y in range(0, min(int(y_above * scale), height), 2):
        for x in range(0, width, 2):
            if changed[x, y] > 24:
                xs.append(x)
                ys.append(y)
    if len(xs) < 200:
        return None
    return (min(xs) / scale, min(ys) / scale, max(xs) / scale, max(ys) / scale)


def _snap_overlay(run, tag, prefix="screenshot-toolbar"):
    """阶段取证截图：应用自身 UIEvidenceCaptureService 优先（唯一无 TCC 依赖通道）

    协议（Sources/QuiteNote/System/Services/UIEvidenceCaptureService.swift）：app 以
    --ui-smoke-run 启动并持有 QN_UI_EVIDENCE_DIR，每 0.1s 轮询 requests/frame-*.request，
    把自己最高层级窗口（截图遮罩正是 screenSaver 级）写到 frames/frame-*.png。
    外部通道（cua / 系统 screencapture）依赖 runner 会话的屏幕录制授权——该授权
    周期性 re-consent 被踢（2026-11-20 实锤两通道同时无产物），只做兜底。

    归档：断言用的这一帧同时落盘到 screenshots/<prefix>-frame-<tag>-<ts>.png（默认前缀
    screenshot-toolbar；screenshot-text 用例传自己的前缀，画廊按「用例名-frame-」识别归属），
    让基线里能看到工具栏本身（2026-11-28 前帧只存在 /tmp/qn-manual，基线截图里
    只有会话前后两张全屏，看不到工具栏）。
    """
    caffeinate(20)
    stem = f"frame-{tag}"
    requests_dir = run.run_dir / "recordings" / "requests"
    frames_dir = run.run_dir / "recordings" / "frames"
    requests_dir.mkdir(parents=True, exist_ok=True)
    frames_dir.mkdir(parents=True, exist_ok=True)
    app_shot = frames_dir / f"{stem}.png"
    app_shot.unlink(missing_ok=True)
    (requests_dir / f"{stem}.request").write_text("")
    source = None
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if app_shot.exists() and app_shot.stat().st_size > 40000:
            source = str(app_shot)
            break
        time.sleep(0.1)

    # 兜底 1/2：cua 截屏（本机已知不稳，重试一次）
    out = f"/tmp/qn-manual/FIN_{tag}.png"
    if os.path.exists(out): os.remove(out)
    if source is None:
        subprocess.run([CUA, "call", "get_desktop_state", "--screenshot-out-file", out],
                       capture_output=True, timeout=60)
        if not (os.path.exists(out) and os.path.getsize(out) > 40000):
            time.sleep(1.0)
            subprocess.run([CUA, "call", "get_desktop_state", "--screenshot-out-file", out],
                           capture_output=True, timeout=60)
        if os.path.exists(out) and os.path.getsize(out) > 40000:
            source = out
    # 兜底 3：系统 screencapture（runner 会话无 TCC 时同样无产物）
    if source is None:
        if os.path.exists(out): os.remove(out)
        subprocess.run(["screencapture", "-x", out], check=False, timeout=30)
        if os.path.exists(out) and os.path.getsize(out) > 40000:
            source = out
    if source is None:
        raise RuntimeError(f"screenshot stage capture failed: {tag} (app 证据服务 + cua×2 + screencapture 全部无产物)")

    # 归一化到 1366 宽：管线的全部像素假设（decode 的 18-50pt 簇宽、dark_band 1432 上限）
    # 都按 cua 时代 1366px 截图标定；app 通道是原生 Retina 2880px，
    # 不归一化则几何全部翻倍（2026-11-20 实锤 KeyError/簇宽过滤失效）。decode 再按
    # 1440pt 换算回逻辑坐标，所以断言里的坐标都是逻辑 pt
    os.makedirs("/tmp/qn-manual", exist_ok=True)  # 此前由 cua 落盘时顺带创建，app 通道需自建
    from PIL import Image
    im = Image.open(source)
    archived = run.run_dir / "screenshots" / f"{prefix}-frame-{tag}-{int(time.time())}.png"
    archived.parent.mkdir(parents=True, exist_ok=True)
    if im.width != 1366:
        normalized = im.resize((1366, round(im.height * 1366 / im.width)), Image.LANCZOS)
        im.close()
        normalized.save(archived)
    else:
        import shutil
        shutil.copy(source, archived)
    return str(archived)


def _annotate_toolbar_frame(frame, markers) -> None:
    """在取证帧上画检测框和量到的数字（逻辑 pt 坐标）。

    markers: [(label, (x, y), color), …]——label 只用 ASCII（PIL 默认字体没有 CJK）。
    标注失败不阻塞断言：帧本身已经落盘，标注只是让基线可读。
    """
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        return
    try:
        im = Image.open(frame).convert("RGB")
        width, height = im.size
        scale_x, scale_y = width / 1440.0, height / 900.0
        draw = ImageDraw.Draw(im)
        for label, (x, y), color in markers:
            cx, cy = x * scale_x, y * scale_y
            half_w, half_h = 26 * scale_x, 20 * scale_y
            draw.rectangle([cx - half_w, cy - half_h, cx + half_w, cy + half_h],
                           outline=color, width=3)
            draw.text((cx + half_w + 6, max(2, cy - 8)), label, fill=color)
        im.save(frame)
    except Exception as exc:
        print(f"[annotate] skipped for {frame}: {exc}", file=sys.stderr)


_CUA_PX_PER_PT = None


def _cua_px_per_pt() -> float:
    """cua 桌面坐标的单位 = 主显示器的原生像素。测试机是 Retina：2880px / 1440pt = 2。

    2026-11-27 实锤：按旧的 1366/1440 换算发过去 (1117,285)→(1326,455) 的拖拽，实际落在
    逻辑坐标 (558,143)→(662,226)——正好除以 2。于是"贴右缘的选区"一直拖在屏幕中间，
    点工具组的点击也一直落在别处，截图工具栏用例的两个阶段从来没真正执行过。
    """
    global _CUA_PX_PER_PT
    if _CUA_PX_PER_PT is None:
        from Quartz import (CGMainDisplayID, CGDisplayCopyDisplayMode,
                            CGDisplayModeGetPixelWidth, CGDisplayModeGetWidth)
        mode = CGDisplayCopyDisplayMode(CGMainDisplayID())
        _CUA_PX_PER_PT = CGDisplayModeGetPixelWidth(mode) / CGDisplayModeGetWidth(mode)
    return _CUA_PX_PER_PT


def _cua_check(out: str, tool: str) -> None:
    """看一眼 cua 的回执。守护进程不在 = 环境坏了，判 BLOCKED；别的 error / pending = 这一步没做成。

    `_drag_overlay` / `_click_overlay` 以前只调用不查回执：cua-driver 守护进程一退，所有点击 / 拖拽静默空转，
    冒烟不报环境坏、只是依赖鼠标的用例变红（2026-12-12 实锤：82 秒跑完、三个用例全红；issue #235）。
    `run_ui_smoke.sh` 开头的探活是第一道，这里是兜底。"""
    text = out.lower()
    if "is not running" in text or "daemon is not" in text:
        raise BlockedError(f"cua {tool} 没执行：{out.strip()[:160]}（真鼠标守护进程 cua-driver 不在）")
    if "error" in text or "pending" in text:
        raise RuntimeError(f"cua {tool} failed: {out.strip()[:160]}")


def _click_overlay(lx, ly):
    """cua desktop foreground 点击（入参是逻辑 pt）"""
    k = _cua_px_per_pt()
    out = _cua_call("click", json.dumps({"scope": "desktop", "delivery_mode": "foreground",
                                         "x": round(lx * k), "y": round(ly * k)}))
    _cua_check(out, "click")
    time.sleep(1.3)


def _drag_overlay(lx1, ly1, lx2, ly2):
    """cua desktop foreground 拖拽（入参是逻辑 pt）"""
    k = _cua_px_per_pt()
    args = {"scope": "desktop", "delivery_mode": "foreground",
            "from_x": round(lx1 * k), "from_y": round(ly1 * k),
            "to_x": round(lx2 * k), "to_y": round(ly2 * k),
            "duration_ms": 500, "steps": 14}
    out = _cua_call("drag", json.dumps(args))
    _cua_check(out, "drag")
    time.sleep(1.4)


_MACOS_AT_LEAST_14 = tuple(int(part) for part in platform.mac_ver()[0].split(".")[:2] if part.isdigit()) >= (14, 0)
RECORD_COLOR = (221, 82, 76)  # 录制钮圆点的实测色（app 证据通道，2026-11-27）
RECORD_OFFSET_DEFAULT = 534   # 默认态：录制钮中心在选中高亮（光标钮）右侧 534pt
TEXT_GROUP_OFFSET = 76        # 文字组钮在光标钮右侧第 3 个：+76pt
WIDEN_DELTA = 234             # 选中带颜色的工具后主栏变宽 234pt（离屏实测 650→884）
RECORD_OFFSET_WIDENED = RECORD_OFFSET_DEFAULT + WIDEN_DELTA - TEXT_GROUP_OFFSET  # 高亮挪到文字钮后：692pt
# 录制钮中心到主栏外框右缘：玻璃面 + 12pt 透明外边距（外框右缘贴边时 = 1432）。
# 录制钮右边还有滚动截图钮（#258），但它只在 macOS 14+ 显示（V2AnnotationToolbar 里按系统版本加的）：
# 有它时玻璃面 87 + 钮宽 34 + 间距 12 = 133pt；macOS 13 上没有这个钮，玻璃面还是 87。
# 测试机 xyz-mac 是 macOS 13——2026-12-25 写死 145 时冒烟的两条「主栏右端出屏」直接红（录制钮 1332 + 145 > 1434）
RECORD_TO_RIGHT_EDGE = 99 + (34 + 12 if _MACOS_AT_LEAST_14 else 0)


def _looks_like_record(path, lx: float, ly: float) -> bool:
    """图上 (lx, ly) 这个逻辑坐标处是不是录制钮的圆点。直接比对颜色，不走聚类：
    工具栏压在橙红色壁纸上时，录制钮会和壁纸连成一簇被整簇丢弃（2026-11-27 实锤）"""
    from PIL import Image
    im = Image.open(path).convert("RGB")
    W, H = im.size
    px = im.load()
    cx, cy = int(lx * W / 1440.0), int(ly * H / 900.0)
    if not (4 <= cx < W - 4 and 4 <= cy < H - 4):
        return False
    for dx in (-3, 0, 3):
        for dy in (-3, 0, 3):
            r, g, b = px[cx + dx, cy + dy]
            if abs(r - RECORD_COLOR[0]) > 16 or abs(g - RECORD_COLOR[1]) > 12 or abs(b - RECORD_COLOR[2]) > 12:
                return False
    return True


def _locate_toolbar(frame, stage: str, screen_h: float, expect_widened: bool):
    """在取证截图里找工具栏：返回 (选中高亮, 录制钮)。

    候选 = 工作区（菜单栏以下、Dock 区以上）里的蓝簇，其中选中工具组的高亮满足
    "录制钮在它右侧 534pt（默认态）或 692pt（选中带颜色的工具后）"，到图上核对颜色
    才算数；背景窗口里的蓝色图标过不了这一关。核对不过 = 主栏宽度不符合预期。

    蓝簇阈值按选中高亮的实测色定（themeOverlaySelected ≈ (60,89,184)，2026-11-27）：
    旧阈值 b>185 恰好漏掉它，蓝簇就只剩右侧的钉图钮——此前"点文本组（蓝钮+76pt）"
    实际点在复制和录制之间，两张阶段截图字节相同，从最早的基线起这个阶段就是空转。
    """
    blues = decode(frame)["B"]
    candidates = sorted((b for b in blues if 60 < b[1] < screen_h - 100),
                        key=lambda t: (round(t[1]), t[0]))
    for highlight in candidates:
        at_default = _looks_like_record(frame, highlight[0] + RECORD_OFFSET_DEFAULT, highlight[1])
        at_widened = _looks_like_record(frame, highlight[0] + RECORD_OFFSET_WIDENED, highlight[1])
        if at_default == at_widened or at_widened != expect_widened:
            continue
        offset = RECORD_OFFSET_WIDENED if expect_widened else RECORD_OFFSET_DEFAULT
        return highlight, (highlight[0] + offset, highlight[1])
    state = "变宽后" if expect_widened else "默认态"
    assert False, (f"{stage}: 没找到{state}的工具栏（主栏宽度不符合预期，或点文字组没生效）"
                   f" 蓝簇={[(round(t[0]), round(t[1])) for t in candidates]}")


# ---------------------------------------------------------------------------
# 截图会话结束后悬浮窗要原样回来（套件 1.7.0）。会话开始时 App 把主面板 / 浮球那扇窗口
# orderOut 掉（免得被截进画面）；9b891d1 的重构删掉了「结束后放回」的接线，截图一次
# 浮球就再不回来。三层断言，任何一层单独都能在什么都看不见时通过：
#   1. 窗口列表——CGWindowList on-screen-only 里重新出现同尺寸的窗口（被收起的窗口不在其中）；
#   2. frame——和会话前一致（容差 1pt）：不居中、不挪窝、模式不变；
#   3. 像素——全屏帧里面板矩形是深色主题（壁纸是橙红色）、浮球矩形是黄色球。
# 放回走 orderFrontRegardless()，所以不断言 key 窗口、不断言 App 在前台。
# 判定部分全是纯函数，test_evidence.py 用合成图证明坏样本判红。
# ---------------------------------------------------------------------------

FRAME_TOLERANCE_PT = 1.0
WINDOW_RESTORE_TIMEOUT_SECONDS = 3.0
# 展开浮球前先让指针在球心停这么久。浮球在后台时（App 不在前台、窗口非 key——用户平时就是这样
# 用它的），第一下点击只会激活 App、不触发点击手势：xyz-mac 2026-12-05 实测（探针 ball_click_probe，
# 平时状态和截图会话刚结束各量一遍）瞬移到球心立刻点 → 球不动；原地再点一下、或者先停 0.8 秒
# （悬停 300ms 后自动聚焦）再点 → 主面板 4~5ms 内回来。像人一样先悬停再点。
BALL_EXPAND_HOVER_SECONDS = 0.8
BALL_WINDOW_WIDTH_RANGE = (76, 84)      # 浮球窗口 80x80（FloatingPanelConstants.ballSize = 80）
BALL_WINDOW_HEIGHT_RANGE = (76, 84)
SHRINK_DOT_HELP = "缩小到浮球"           # ShrinkButton 的 .help（FloatingPanelButtons.swift）
# 头部两颗 12pt 圆点在左侧栏（64pt）右边，不在窗口最左上角：2026-12-05 在 xyz-mac 的整屏帧
# （run 1ce7cbab）里量到红点 (734,86)、黄点 (754,86)，面板 frame 起点 (648,63)——即 +86 / +106、+23。
# 搜索带 = 面板顶部 x∈[+64, +200]、y∈[0, +46]pt：这一带里只有黄点是黄的（标题是白字）。
SHRINK_DOT_SEARCH = ((64.0, 200.0), (0.0, 46.0))   # 相对面板左上角的 x 范围、y 范围（pt）
# themeYellow500 #EAB308 = (234,179,8)。判据 r>165、g>120、b<80、r>g>b 是协调方 2026-12-05 在
# xyz-mac 用一次性探针在修复分支的包（35d01ec）上实测定的：头部黄点静止色 (183,148,57)，
# 浮球 56pt 黄圆压在壁纸上，80x80 矩形里黄色占比 0.350，黄色质心 = 矩形中心（差 0.1pt）。
# 这个判据会把壁纸的亮黄段也算成黄（实测 (250,202,75)）：质心必须还在窗口正中，挡掉「黄段盖住
# 一部分」的情况；整个窗口泡在均匀黄段里时像素层分不出球和壁纸，由窗口列表 + frame 两层兜底。
# CI 里球在面板中心（面板新库默认居中），那里壁纸是橙红。
BALL_YELLOW_R_MIN, BALL_YELLOW_G_MIN, BALL_YELLOW_B_MAX = 165, 120, 80
BALL_YELLOW_RATIO_FLOOR = 0.20            # 实测 0.350 的一半多一点
BALL_YELLOW_RATIO_MIN_FRACTION = 0.80
BALL_CENTROID_TOLERANCE_PT = 3.0          # 质心必须在窗口正中（实测差 0.1pt）
# 深色主题像素：面板底 themeGray900 (17,24,39)（截图里实测 (15,18,27) / (19,24,37)）、卡片 / 输入框
# gray800、禁用钮 gray600 ≈ (75,85,99) 都在 max 通道 100 以内；橙红壁纸的 r 远高于此。
DARK_MAX_CHANNEL = (100, 100, 115)
# 面板矩形深色占比门限。绝对下限保证「标定帧本身没拍到面板」时判红，而不是双双为 0 通过；
# 相对下限按会话前的标定值算，免得依赖面板里卡片的具体内容。实测（xyz-mac 2026-12-05，run
# 1ce7cbab 的整屏帧）：面板可见时 0.990；壁纸的深蓝段单独量是 0.18（左半屏）/ 0.25（含深蓝带的
# 任意 520x640 矩形）——被收起后那里只剩壁纸，远低于门限 max(0.30, 标定×0.85, 标定−0.10) ≈ 0.89。
PANEL_DARK_RATIO_FLOOR = 0.30
PANEL_DARK_RATIO_MAX_DROP = 0.10
PANEL_DARK_RATIO_MIN_FRACTION = 0.85
PIXEL_RECT_INSET_PT = 6.0               # 裁掉圆角 / 阴影边缘


def frames_match(a, b, tolerance: float = FRAME_TOLERANCE_PT) -> bool:
    """两个 [x, y, w, h] 的每个分量都在 tolerance 以内（含）。"""
    if not a or not b or len(a) != 4 or len(b) != 4:
        return False
    return all(abs(float(a[i]) - float(b[i])) <= tolerance for i in range(4))


def restore_problems(before, frames, tolerance: float, size) -> list[str]:
    """会话结束后窗口为什么不算「原样回来」（空 = 回来了）。

    size = ((宽下限, 宽上限), (高下限, 高限))，和 window_of_size 同形。先按尺寸在 on-screen
    列表里找同尺寸窗口（找不到 = 没回来），再要求其中一个和会话前的 frame 一致（都不一致 =
    回来了但挪了位置 / 换了模式）。
    """
    if not before:
        return ["没有会话前的 frame 可比"]
    same_size = [f for f in (frames or []) if window_of_size([f], size[0], size[1])]
    if not same_size:
        return [f"on-screen 窗口列表里没有 {size[0][0]}-{size[0][1]}x{size[1][0]}-{size[1][1]} 的窗口（被收起后没放回）"]
    if not any(frames_match(before, f, tolerance) for f in same_size):
        return [f"回来了但 frame 变了：会话前 {[round(v, 1) for v in before]}，现在 {[[round(v, 1) for v in f] for f in same_size]}"]
    return []


def dark_theme_pixel(r: int, g: int, b: int) -> bool:
    return (r <= DARK_MAX_CHANNEL[0] and g <= DARK_MAX_CHANNEL[1] and b <= DARK_MAX_CHANNEL[2])


def ball_yellow_pixel(r: int, g: int, b: int) -> bool:
    return r > BALL_YELLOW_R_MIN and g > BALL_YELLOW_G_MIN and b < BALL_YELLOW_B_MAX and r > g > b


def color_ratio(path: Path, rect, scale: float, predicate, step: int = 2, inset_pt: float = PIXEL_RECT_INSET_PT) -> float:
    """全屏帧里 rect（pt，屏幕坐标）内满足 predicate 的采样像素占比（向内缩 inset_pt）。"""
    from PIL import Image
    with Image.open(path) as image:
        pixels = image.convert("RGB").load()
        width, height = image.size
    x0, y0 = max(0, int((rect[0] + inset_pt) * scale)), max(0, int((rect[1] + inset_pt) * scale))
    x1, y1 = min(width, int((rect[0] + rect[2] - inset_pt) * scale)), min(height, int((rect[1] + rect[3] - inset_pt) * scale))
    total = counted = 0
    for y in range(y0, y1, step):
        for x in range(x0, x1, step):
            total += 1
            if predicate(*pixels[x, y]):
                counted += 1
    return counted / total if total else 0.0


def shrink_dot_center(entries, panel):
    """AX 树里帮助文字 == 缩小到浮球 的那个点的中心（pt）；不在面板头部搜索带里或没有就 None。"""
    left, top, width, height = shrink_dot_search_rect(panel)
    right, bottom = left + width, top + height
    for entry in entries or []:
        frame = entry.get("frame")
        if entry.get("help") != SHRINK_DOT_HELP or not frame:
            continue
        cx, cy = frame[0] + frame[2] / 2, frame[1] + frame[3] / 2
        if left <= cx <= right and top <= cy <= bottom:
            return cx, cy
    return None


def shrink_dot_search_rect(panel):
    """面板头部找黄点的搜索带（pt，屏幕坐标）：[x, y, w, h]。"""
    (x0, x1), (y0, y1) = SHRINK_DOT_SEARCH
    return panel[0] + x0, panel[1] + y0, x1 - x0, y1 - y0


def color_cluster_center(path: Path, rect, scale: float, predicate, min_pixels: int = 12):
    """全屏帧里 rect（pt，屏幕坐标）内满足 predicate 的像素簇的质心（pt）；像素数不足 min_pixels 返回 None。"""
    from PIL import Image
    with Image.open(path) as image:
        pixels = image.convert("RGB").load()
        width, height = image.size
    x0, y0 = max(0, int(rect[0] * scale)), max(0, int(rect[1] * scale))
    x1, y1 = min(width, int((rect[0] + rect[2]) * scale) + 1), min(height, int((rect[1] + rect[3]) * scale) + 1)
    sx = sy = count = 0
    for y in range(y0, y1):
        for x in range(x0, x1):
            if predicate(*pixels[x, y]):
                sx += x
                sy += y
                count += 1
    if count < min_pixels:
        return None
    return (sx / count + 0.5) / scale, (sy / count + 0.5) / scale


def _help_entries(element, max_depth: int = 22, _depth: int = 0) -> list[dict]:
    """一棵 AX 子树里所有带 AXHelp 的节点（不分角色：ShrinkButton 是 Circle + onTapGesture，
    不是 AXButton，collect_ax_entries 那套只收带标签的控件，收不到它）。AXMenu 整支剪掉。"""
    if _depth > max_depth:
        return []
    if _ax_string(_ax_attribute(element, "AXRole")) == "AXMenu":
        return []
    out = []
    help_text = _ax_string(_ax_attribute(element, "AXHelp"))
    if help_text:
        frame = driver_global.bounding_frame(element) if driver_global is not None else None
        out.append({"help": help_text, "frame": list(frame) if frame else None})
    for child in _ax_children(element):
        out += _help_entries(child, max_depth, _depth + 1)
    return out


def yellow_fill(path: Path, rect, scale: float, inset_pt: float = PIXEL_RECT_INSET_PT):
    """rect（pt，屏幕坐标）里的黄色像素：(占比, 质心 pt 或 None)。质心按窗口中心算是「球在正中」的依据。"""
    from PIL import Image
    with Image.open(path) as image:
        pixels = image.convert("RGB").load()
        width, height = image.size
    x0, y0 = max(0, int((rect[0] + inset_pt) * scale)), max(0, int((rect[1] + inset_pt) * scale))
    x1, y1 = min(width, int((rect[0] + rect[2] - inset_pt) * scale)), min(height, int((rect[1] + rect[3] - inset_pt) * scale))
    total = count = 0
    sum_x = sum_y = 0.0
    for y in range(y0, y1):
        for x in range(x0, x1):
            total += 1
            if ball_yellow_pixel(*pixels[x, y]):
                count += 1
                sum_x += x
                sum_y += y
    if not total or not count:
        return (count / total if total else 0.0), None
    return count / total, ((sum_x / count + 0.5) / scale, (sum_y / count + 0.5) / scale)


def ball_pixel_problems(rect, baseline_ratio: float, baseline_centroid, after_ratio: float,
                        after_centroid, what: str = "浮球") -> list[str]:
    """浮球像素层判定（纯函数）：标定帧要是一颗居中的黄球，会话后占比不能比标定值低太多、质心不挪。

    rect = 会话前窗口 frame（球在它正中）；只看占比不看质心不行——壁纸亮黄段也能把占比顶上去。
    """
    problems = []
    centre = (rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
    if baseline_ratio < BALL_YELLOW_RATIO_FLOOR:
        problems.append(f"{what}会话前的标定帧里黄色占比只有 {baseline_ratio:.3f}（< {BALL_YELLOW_RATIO_FLOOR}）——标定帧没拍到{what}，像素层无效")
    if baseline_centroid is None or not frames_match(baseline_centroid + (0.0, 0.0), centre + (0.0, 0.0), BALL_CENTROID_TOLERANCE_PT):
        problems.append(f"{what}会话前标定帧的黄色质心 {baseline_centroid} 不在窗口正中 {centre}（容差 {BALL_CENTROID_TOLERANCE_PT}pt）")
    threshold = max(BALL_YELLOW_RATIO_FLOOR, baseline_ratio * BALL_YELLOW_RATIO_MIN_FRACTION)
    if after_ratio < threshold:
        problems.append(f"{what}会话后黄色占比 {after_ratio:.3f} < 门限 {threshold:.3f}（标定 {baseline_ratio:.3f}）")
    if after_centroid is None or not frames_match(after_centroid + (0.0, 0.0), centre + (0.0, 0.0), BALL_CENTROID_TOLERANCE_PT):
        problems.append(f"{what}会话后黄色质心 {after_centroid} 不在窗口正中 {centre}（容差 {BALL_CENTROID_TOLERANCE_PT}pt）")
    return problems


def panel_pixel_problems(baseline_ratio: float, after_ratio: float, what: str = "主面板") -> list[str]:
    """主面板像素层判定（纯函数）：标定帧的深色占比必须过绝对下限，会话后不能比标定值低太多。"""
    problems = []
    if baseline_ratio < PANEL_DARK_RATIO_FLOOR:
        problems.append(f"{what}会话前的标定帧里深色像素只有 {baseline_ratio:.3f}（< {PANEL_DARK_RATIO_FLOOR}）——标定帧没拍到{what}，像素层无效")
    threshold = max(PANEL_DARK_RATIO_FLOOR, baseline_ratio * PANEL_DARK_RATIO_MIN_FRACTION,
                    baseline_ratio - PANEL_DARK_RATIO_MAX_DROP)
    if after_ratio < threshold:
        problems.append(f"{what}会话后深色像素占比 {after_ratio:.3f} < 门限 {threshold:.3f}（标定 {baseline_ratio:.3f}）")
    return problems


def _find_shrink_dot(driver: AXDriver, panel, run: Run, width: float, height: float):
    """黄色「缩小到浮球」点的屏幕坐标：先问辅助功能树（AXHelp），找不到再在全屏帧的面板头部找黄色小簇的质心。"""
    point = None
    source = "ax"
    for window in driver.ax_window_elements():
        frame = driver.bounding_frame(window)
        if frame and frames_match(frame, panel, 2.0):
            point = shrink_dot_center(_help_entries(window), panel)
            if point is not None:
                break
    if point is None:
        shot = _capture_display_frame(run, "screenshot-toolbar-restore-shrink-dot", (width, height))
        scale = shot_scale(shot, width)
        area = shrink_dot_search_rect(panel)
        # 12pt 的圆 ≈ 113pt²；面积的四分之一就够算质心
        point = color_cluster_center(shot, area, scale, ball_yellow_pixel, min_pixels=int(113 * scale * scale / 4))
        source = f"pixels:{Path(shot).name}"
        crop_to_panel(shot, panel, scale, display_size=(width, height), margin_pt=0)
    if point is None:
        raise RuntimeError(f"找不到「{SHRINK_DOT_HELP}」黄点：AX 树里没有帮助文字匹配的节点，"
                           f"面板头部搜索带 {[round(v) for v in shrink_dot_search_rect(panel)]} 的全屏帧里也没有黄色小簇; panel={panel}")
    return point, source


def shot_scale(path: Path, display_width: float) -> float:
    from PIL import Image
    with Image.open(path) as image:
        return image.width / display_width


def _capture_display_frame(run: Run, name: str, display_size) -> Path:
    """一张全屏帧：cua 截屏优先，拿不到或不是整屏就退到系统 screencapture（Run.capture 同一通道，
    闪记用例的像素层靠的就是它）。两条都不给整屏帧时直接判红——像素层没有依据，不能静默跳过。"""
    try:
        path = _capture_main_display(run, name)
        if frame_is_full_display(path, display_size):
            return path
    except (RuntimeError, OSError):
        pass
    relative = run.capture(name)
    if not relative:
        raise RuntimeError(f"像素层拿不到全屏帧（{name}）：cua 截屏和系统 screencapture 都没有产物")
    path = run.run_dir / relative
    if not frame_is_full_display(path, display_size):
        raise RuntimeError(f"像素层拿到的不是整屏帧（{name}）：{relative} 是应用自渲染的窗口帧，没有屏幕原点")
    return path


def smoke_screenshot_toolbar(run: Run, driver: AXDriver) -> str:
    """截图工具栏回归（2026-10-21 重写；2026-11-27 把一直空转的阶段修成真测）。

    用选中工具组的高亮（蓝簇）做像素锚定，录制钮位置由高亮推算后到图上核对颜色。
    壁纸是橙红色、会污染红色聚类，暗带右端又会被工具栏背后的深色窗口污染，
    所以这两样都不参与断言。全程 cua 输入 + 应用内取证截图 + caffeinate。

    断言（坐标都是逻辑 pt）：
    - 主栏宽度符合当前状态：默认态录制钮在"高亮 + 534"，选中带颜色的工具后在"高亮 + 692"
      （换工具真的发生，主栏变宽 234）
    - 出屏：录制钮 + 88 不超过屏幕右缘（主栏右缘贴边时等式正好成立）
    - 换工具不横跳：选中高亮还在点击处——主栏左缘锚定、只向右生长；唯一允许的
      位移是右缘放不下时的整体左移（阶段 2 的右缘选区 = 让位 234pt）
    阶段 3 / 4 用屏幕中间的选区再测一遍：不存在贴边让位，才能区分"左缘锚定"和
    旧行为"重新居中"（旧行为下高亮会左移 117pt）。

    会话放回（套件 1.7.0）：每次点「复制」结束后，会话开始时被收起的主面板要原样回来——窗口列表、
    frame（≤1pt）、像素三层（_assert_restored）；末尾缩到浮球再开会话测一次并展开回去
    （_check_ball_restore）。
    """
    width, height = _main_display_size()
    pid = driver.pid

    def _start_session():
        # ⚠️ 触发方式勿改（2026-10-22 3901435 重构曾误删触发行，套件永远"overlay did not
        # appear"，直到 2026-11-20 才发现）：从状态菜单发起截图会话
        _press_status_menu_item("捕获屏幕截图")
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and _overlay_window_count(pid) == 0:
            time.sleep(0.05)
        assert _overlay_window_count(pid) > 0, "screenshot overlay did not appear"
        time.sleep(1.0)

    def _end_session_by_copy(record):
        """点绿色「复制」钮结束会话。冒烟环境里键盘事件到不了应用，ESC 关不掉截图会话
        （2026-11-27 复核测试机 11-25 以来每一轮冒烟日志：会话开始 1 次、结束 0 次），
        所以换场景只能走鼠标。复制钮在录制钮左侧 45pt"""
        _click_overlay(record[0] - 45, record[1])
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and _overlay_window_count(pid) != 0:
            time.sleep(0.05)
        assert _overlay_window_count(pid) == 0, "点复制后截图遮罩没有收起"

    def _locate(frame, stage: str, expect_widened: bool):
        highlight, record = _locate_toolbar(frame, stage, height, expect_widened)
        assert record[0] + RECORD_TO_RIGHT_EDGE <= 1432 + 2, f"{stage}: 主栏右端出屏（录制钮 {record[0]:.0f}）"
        return highlight, record

    # 会话前主面板必须在屏（driver.windows() 是 CGWindowList on-screen-only，被收起的窗口不在
    # 里面——这正是「看得见」的信号）。此刻不可见就是前置条件不成立，直接判红，不放水。
    panel_before = find_panel_frame([w["frame"] for w in driver.windows()])
    if panel_before is None:
        raise RuntimeError(f"截图会话开始前主面板不可见，无法断言「会话结束后放回」; cgwindows={driver.windows()} "
                           f"axwindows={driver.ax_windows()}")
    restores: list[str] = []
    restore_shots: list[str] = []

    def _assert_restored(label, what, before, size, pixel_check):
        """三层：on-screen 窗口列表 → frame 一致 → 像素。pixel_check(整屏帧, scale) → (说明, 问题列表)。
        返回证据帧文件名；任一层不过就带着窗口清单和帧名判红。"""
        deadline = time.monotonic() + WINDOW_RESTORE_TIMEOUT_SECONDS
        problems = ["not polled yet"]
        while time.monotonic() < deadline:
            problems = restore_problems(before, [w["frame"] for w in driver.windows()], FRAME_TOLERANCE_PT, size)
            if not problems:
                break
            time.sleep(0.1)
        if problems:
            raise RuntimeError(f"{label}: 截图会话结束后{what}没有原样回来——{'；'.join(problems)}; "
                               f"cgwindows={driver.windows()}")
        shot = _capture_display_frame(run, f"screenshot-toolbar-restore-{label}", (width, height))
        scale = shot_scale(shot, width)
        measured, problems = pixel_check(shot, scale)
        crop_to_panel(shot, before, scale, display_size=(width, height))
        if problems:
            raise RuntimeError(f"{label}: {'；'.join(problems)}; shot={shot.name}")
        restores.append(f"{label} {before[2]:.0f}x{before[3]:.0f}@({before[0]:.0f},{before[1]:.0f}) frame 一致、{measured}")
        restore_shots.append(shot.name)
        return shot.name

    baseline_shot = _capture_display_frame(run, "screenshot-toolbar-restore-panel-before", (width, height))
    panel_dark_before = color_ratio(baseline_shot, panel_before, shot_scale(baseline_shot, width), dark_theme_pixel)
    if panel_dark_before < PANEL_DARK_RATIO_FLOOR:
        raise RuntimeError(f"会话前的标定帧里主面板矩形深色像素只有 {panel_dark_before:.3f}（< {PANEL_DARK_RATIO_FLOOR}）："
                           f"面板被别的窗口盖住，或这帧不是整屏帧; panel={panel_before} shot={baseline_shot.name}")
    crop_to_panel(baseline_shot, panel_before, shot_scale(baseline_shot, width), display_size=(width, height))
    restore_shots.append(baseline_shot.name)

    def _panel_pixels(shot, scale):
        ratio = color_ratio(shot, panel_before, scale, dark_theme_pixel)
        return (f"深色像素 {ratio:.3f}/标定 {panel_dark_before:.3f}",
                panel_pixel_problems(panel_dark_before, ratio))

    def _panel_back(label):
        return _assert_restored(label, "主面板", panel_before,
                                (MAIN_PANEL_WIDTH_RANGE, MAIN_PANEL_HEIGHT_RANGE), _panel_pixels)

    def _ball_back(label, ball_before, baseline_ratio, baseline_centroid):
        def pixel_check(shot, scale):
            ratio, centroid = yellow_fill(shot, ball_before, scale)
            problems = ball_pixel_problems(ball_before, baseline_ratio, baseline_centroid, ratio, centroid)
            return f"黄色 {ratio:.3f}/标定 {baseline_ratio:.3f} 质心 {None if centroid is None else (round(centroid[0], 1), round(centroid[1], 1))}", problems
        return _assert_restored(label, "浮球", ball_before, BALL_SIZE, pixel_check)

    # 阶段 1 / 2：贴右缘的选区（主栏被右缘钳住）
    archived_frames = []

    def _archive(frame, stage_label, highlight, record, target=None):
        # 断言用的帧已在 screenshots/ 落盘（_snap_overlay），这里补画检测框：
        # 青色=选中高亮、红色=录制钮、黄色=点击目标，label 带量到的数字
        markers = [
            (f"hi {highlight[0]:.0f},{highlight[1]:.0f}", (highlight[0], highlight[1]), (0, 255, 255)),
            (f"rec {record[0]:.0f},{record[1]:.0f}", (record[0], record[1]), (255, 60, 60)),
        ]
        if target is not None:
            markers.append((f"click {target[0]:.0f}", (target[0], target[1]), (255, 220, 0)))
        _annotate_toolbar_frame(frame, markers)
        archived_frames.append(Path(frame).name)

    _start_session()
    _drag_overlay(1178, 300, 1398, 480)
    p1 = _snap_overlay(run, "stage1_default")
    B1, R1 = _locate(p1, "右缘默认态", expect_widened=False)
    _archive(p1, "右缘默认态", B1, R1)
    print(f"[stage1] 右缘默认态 高亮 {B1} 录制钮 {R1} 暗带右端 {dark_band_right(p1, width, B1[1]):.0f}/1432")

    # 阶段 2：右缘选区上点文字组。主栏左缘锚定不动、只向右生长，唯一允许的位移是右缘
    # 放不下时的整体左移：预期位移 = min(0, 1432 − (主栏右缘 + 234))，主栏右缘 = 录制钮 + 88
    target2 = B1[0] + TEXT_GROUP_OFFSET
    _click_overlay(target2, B1[1])
    p2 = _snap_overlay(run, "stage2_widened")
    B2, R2 = _locate(p2, "右缘换工具后", expect_widened=True)
    _archive(p2, "右缘换工具后", B2, R2, target=(target2, B1[1]))
    shift2 = min(0.0, 1432 - (R1[0] + RECORD_TO_RIGHT_EDGE + WIDEN_DELTA))
    stayed2 = abs(B2[0] - (target2 + shift2)) <= 6 and abs(B2[1] - B1[1]) <= 4
    print(f"[stage2] 右缘换工具 高亮 {B2} 录制钮 {R2}（点击 {target2:.0f}，预期高亮 {target2 + shift2:.0f}）"
          f"暗带右端 {dark_band_right(p2, width, B2[1]):.0f}/1432 {'✓高亮未横跳' if stayed2 else '✗横跳'}")
    assert stayed2, (f"换工具后选中高亮横跳：点击 {target2:.0f} → 高亮 {B2[0]:.0f}"
                     f"（预期 {target2 + shift2:.0f}，贴边让位 {shift2:.0f}pt）")
    _end_session_by_copy(R2)
    _panel_back("panel-1")

    # 阶段 3 / 4：新会话、屏幕中间的选区。两种宽度都放得下，不存在贴边让位
    _start_session()
    _drag_overlay(420, 300, 760, 480)
    p3 = _snap_overlay(run, "stage3_mid_default")
    B3, R3 = _locate(p3, "居中默认态", expect_widened=False)
    _archive(p3, "居中默认态", B3, R3)
    print(f"[stage3] 居中默认态 高亮 {B3} 录制钮 {R3}")
    target4 = B3[0] + TEXT_GROUP_OFFSET
    _click_overlay(target4, B3[1])
    p4 = _snap_overlay(run, "stage4_mid_text")
    B4, R4 = _locate(p4, "居中换工具后", expect_widened=True)
    _archive(p4, "居中换工具后", B4, R4, target=(target4, B3[1]))
    stayed4 = abs(B4[0] - target4) <= 6 and abs(B4[1] - B3[1]) <= 4
    print(f"[stage4] 居中换工具 高亮 {B4} 录制钮 {R4}（点击 {target4:.0f}）"
          f"暗带右端 {dark_band_right(p4, width, B4[1]):.0f}/1432 {'✓高亮未横跳' if stayed4 else '✗横跳'}")
    assert stayed4, f"换工具后选中高亮横跳：点击 {target4:.0f} → 高亮 {B4[0]:.0f}"
    _end_session_by_copy(R4)
    _panel_back("panel-2")

    # 浮球态（用户报的真实场景）：真鼠标点面板头部黄色「缩小到浮球」，开一次会话、拖选区、点复制，
    # 浮球要原样回来；最后点浮球中心展开回主面板，后面没有别的断言依赖它，但下一轮运行的起点要一致。
    ball = _check_ball_restore(run, driver, width, height, panel_before,
                               _start_session, _end_session_by_copy, _ball_back)
    restore_shots += ball["shots"]

    return (f"toolbar ok: 右缘换工具高亮 {target2:.0f}→{B2[0]:.0f}（贴边让位 {shift2:.0f}pt）、"
            f"居中换工具高亮 {target4:.0f}→{B4[0]:.0f} 未横跳；"
            f"录制钮 {R2[0]:.0f}/{R4[0]:.0f} 均屏内；"
            f"frames={','.join(archived_frames)}；会话结束后悬浮窗放回 {'；'.join(restores)}"
            f"；{ball['detail']}；restore-shots={','.join(restore_shots)}")


# ---------------------------------------------------------------------------
# 截图文字工具（套件 1.11.0，PR #181：编辑框改成真 NSTextView 之后的行为回归）。
# 编辑框是 AX 够得着的 AXTextArea，打字 / 光标 / 全选 / 复制都在 AX 值上断言；
# 工具栏定位复用 screenshot-toolbar 的像素锚定（_locate_toolbar）。
# 行为依据：2026-12-09 在测试机对探针 screenshot_text_probe.py 实测（绿证 / 红证各一遍）。
# ---------------------------------------------------------------------------

# 屏幕中间选区（逻辑 pt），同 smoke_screenshot_toolbar 阶段 3/4 的坐标，不自创：
# 选区贴边时主栏被整体钳制，_locate_toolbar 按「录制钮在高亮 +534/+692」核对宽度会核对不上
SCREENSHOT_TEXT_SELECTION = (420.0, 300.0, 760.0, 480.0)
# 在选区里点一下放文字的位置：离选区左上角几十 pt，别碰工具栏（工具栏在选区下方 28pt 起）
SCREENSHOT_TEXT_AT = (455.0, 340.0)
SCREENSHOT_TEXT_TIMEOUT_SECONDS = 3.0
# 键码：← / A / C / Esc（CGEventCreateKeyboardEvent 的 virtual keycode）
SCREENSHOT_TEXT_KEY_LEFT, SCREENSHOT_TEXT_KEY_A, SCREENSHOT_TEXT_KEY_C, SCREENSHOT_TEXT_KEY_ESC = 123, 0, 8, 53
SCREENSHOT_TEXT_CMD_FLAG = 1 << 20          # kCGEventFlagMaskCommand
SCREENSHOT_TEXT_EDITOR_ROLES = ("AXTextArea", "AXTextField")


def _key_event(code: int, flags: int = 0, chars: str | None = None) -> None:
    """合成一次按键。chars 给定时用 CGEventKeyboardSetUnicodeString 把 Unicode 串挂到
    key-down 事件上：文本视图按 insertText 收，不经输入法直接落字（中文不进组词态）。
    冒烟 driver 由 gui_smoke_launcher 在 launcher 的 GUI 会话里起，键盘事件能到 App
    ——2026-12-09 探针在测试机实测（此前「键盘到不了应用」是 cliclick kp:esc 这一类到不了）。"""
    from Quartz import (CGEventCreateKeyboardEvent, CGEventKeyboardSetUnicodeString, CGEventPost,
                        CGEventSetFlags, CGEventSourceCreate, kCGEventSourceStateHIDSystemState)
    source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState)
    for key_down in (True, False):
        event = CGEventCreateKeyboardEvent(source, code, key_down)
        CGEventSetFlags(event, flags)
        if chars and key_down:
            CGEventKeyboardSetUnicodeString(event, len(chars), chars)
        CGEventPost(kCGEventSourceStateHIDSystemState, event)
        time.sleep(0.02)


# 两次单击之间隔多久（不含 cliclick 自己的启动时间）：要在系统的双击间隔（NSEvent.doubleClickInterval，默认 0.5 秒）之内
DOUBLE_CLICK_GAP_SECONDS = 0.12


def _double_click_overlay(lx: float, ly: float) -> None:
    """真双击 = 两次独立的单击，中间隔 DOUBLE_CLICK_GAP_SECONDS（逻辑 pt）。

    别用两次 cua click 凑：每次调用约 0.9 秒，两下隔了 1.9 秒（2026-12-09 实测），App 不认成双击。
    也别用 cliclick 的 dc（2026-12-11 之前是它）：dc 一次调用里连发两下，第二下带系统的「第 2 下」标记，
    按下和抬起落在同一毫秒——测试机上实测，Dev 包的 Sparkle 处在「已发现新版本」状态时，这种第 2 下的
    「抬起」会在系统层丢掉（任何 App 的收事件关口都见不到它，系统眼里鼠标一直按着；130 次双击丢 4～24 次），
    App 就只收到一下单击、重新编辑打不开（issue #233）。App 自己的双击判定只看两次点击的时间和距离、不看
    系统标记，所以两次单击照样是双击：同一个干扰条件下 130 次、260 个按下 / 抬起一个不丢。"""
    for click in (1, 2):
        subprocess.run(["/usr/local/bin/cliclick", f"c:{round(lx)},{round(ly)}"], check=False, timeout=20,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if click == 1:
            time.sleep(DOUBLE_CLICK_GAP_SECONDS)
    time.sleep(0.7)


def _ax_selected_text_range(element) -> tuple | None:
    """AXSelectedTextRange → (location, length)（UTF-16 单位）。PyObjC 把 CFRange 包成嵌套结构，
    这里只取最后两个整数（探针 screenshot_text_probe._ax_range 同款）。"""
    from ApplicationServices import AXValueGetValue, kAXValueCFRangeType
    value = _ax_attribute(element, "AXSelectedTextRange")
    if value is None:
        return None

    def flatten(thing):
        if isinstance(thing, (tuple, list)):
            for item in thing:
                yield from flatten(item)
        elif isinstance(thing, bool):
            yield int(thing)
        elif isinstance(thing, int):
            yield thing
        else:
            for name in ("location", "length"):
                try:
                    yield int(getattr(thing, name))
                except Exception:
                    pass

    try:
        numbers = list(flatten(AXValueGetValue(value, kAXValueCFRangeType, None)))
    except Exception:
        return None
    return tuple(numbers[-2:]) if len(numbers) >= 2 else None


def _screenshot_text_nodes(pid: int) -> list[dict]:
    """App AX 树里全部文本类节点（AXTextArea / AXTextField / AXComboBox / AXSearchField），
    带 frame（全局逻辑 pt）、AXValue、AXSelectedTextRange、AXFocused。
    主面板的搜索框也在同一棵树里——调用方按「位置落在截图选区里」过滤。"""
    from ApplicationServices import (AXUIElementCreateApplication, AXValueGetValue,
                                     kAXValueCGPointType, kAXValueCGSizeType)
    roles = ("AXTextArea", "AXTextField", "AXComboBox", "AXSearchField")
    found, stack, visited = [], [(AXUIElementCreateApplication(pid), 0)], 0
    while stack and visited < 8000 and len(found) < 80:
        element, depth = stack.pop()
        visited += 1
        role = _ax_string(_ax_attribute(element, "AXRole"))
        if role in roles:
            position, size = _ax_attribute(element, "AXPosition"), _ax_attribute(element, "AXSize")
            frame = None
            if position is not None and size is not None:
                try:
                    _, point = AXValueGetValue(position, kAXValueCGPointType, None)
                    _, box = AXValueGetValue(size, kAXValueCGSizeType, None)
                    frame = [round(point.x, 1), round(point.y, 1), round(box.width, 1), round(box.height, 1)]
                except Exception:
                    frame = None
            found.append({
                "role": role, "frame": frame,
                "value": _ax_string(_ax_attribute(element, "AXValue")),
                "selected": _ax_selected_text_range(element),
                "focused": bool(_ax_attribute(element, "AXFocused")),
            })
        for child in reversed(_ax_children(element)):
            stack.append((child, depth + 1))
    return found


def _screenshot_text_fields(pid: int, selection: tuple) -> list[dict]:
    """位置落在截图选区里的文本框（编辑框创建后其 frame 落在选区内；主面板搜索框按位置排掉）。
    selection = (x1, y1, x2, y2) 逻辑 pt，判法和探针一致：节点 frame 的左上角落在选区矩形内。"""
    x1, y1, x2, y2 = selection
    return [node for node in _screenshot_text_nodes(pid)
            if node["frame"] and x1 <= node["frame"][0] <= x2 and y1 <= node["frame"][1] <= y2]


def _wait_screenshot_text_field(pid: int, selection: tuple, timeout: float) -> dict:
    """等选区里出现 AXFocused 的编辑框（最多 timeout 秒）；等不到带整棵树的文本类节点清单判红，
    免得为了看 AX 树再跑一轮。"""
    deadline = time.monotonic() + timeout
    fields: list[dict] = []
    while time.monotonic() < deadline:
        fields = _screenshot_text_fields(pid, selection)
        focused = [f for f in fields if f["focused"]]
        if focused:
            return focused[0]
        time.sleep(0.15)
    nodes = _screenshot_text_nodes(pid)
    listing = "; ".join(f"{n['role']}@{n['frame']} value={n['value'][:20]!r} focused={n['focused']}"
                        for n in nodes[:20]) or "整棵 AX 树里一个文本类节点都没有"
    if fields:
        raise RuntimeError(f"截图选区里出现了文本框但没有一个 AXFocused=true：{fields}；AX 树文本节点：{listing}")
    raise RuntimeError(f"点了选区后 {timeout:.0f} 秒内编辑框（AXTextArea/AXTextField 且 AXFocused）没出现；"
                       f"AX 树文本节点：{listing}")


def _find_ax_text(pid: int, needle: str) -> str | None:
    """App 的 AX 树里有没有含 needle 的文字节点（找旧实现的「再按一次退出」toast 用）。"""
    from ApplicationServices import AXUIElementCreateApplication
    stack, seen = [AXUIElementCreateApplication(pid)], 0
    while stack and seen < 8000:
        element = stack.pop()
        seen += 1
        for name in ("AXValue", "AXTitle", "AXDescription"):
            value = _ax_attribute(element, name)
            if isinstance(value, str) and needle in value:
                return value
        stack.extend(_ax_children(element))
    return None


def _pasteboard_snapshot() -> list[tuple[str, bytes]]:
    """记下 General pasteboard 现有的每种 type 和数据。⌘C 断言会覆盖剪贴板，
    用例结束（成败都算）要原样写回——跑完别把测试机 / 后续用例的剪贴板内容弄丢。"""
    from AppKit import NSPasteboard
    board = NSPasteboard.generalPasteboard()
    saved: list[tuple[str, bytes]] = []
    for type_name in list(board.types() or []):
        data = board.dataForType_(type_name)
        if data is not None:
            saved.append((str(type_name), bytes(data)))
    return saved


def _pasteboard_restore(saved: list[tuple[str, bytes]]) -> None:
    """把快照原样写回（declareTypes 清板后逐 type setData）。完整恢复失败时至少把原来的
    纯文本写回；连纯文本都没有时才把失败抛出去。"""
    from AppKit import NSData, NSPasteboard
    board = NSPasteboard.generalPasteboard()
    try:
        board.declareTypes_owner_([name for name, _ in saved], None)
        for name, data in saved:
            if not board.setData_forType_(NSData.dataWithBytes_length_(data, len(data)), name):
                raise RuntimeError(f"type {name} setData returned false")
    except Exception as exc:
        plain = next((data.decode("utf-8", "replace") for name, data in saved
                      if name == "public.utf8-plain-text"), None)
        if plain is None:
            raise
        board.declareTypes_owner_(["public.utf8-plain-text"], None)
        board.setString_forType_(plain, "public.utf8-plain-text")
        print(f"[screenshot-text] pasteboard 完整恢复失败（{exc}），已按纯文本写回", file=sys.stderr)


def _pasteboard_plain_text() -> str | None:
    from AppKit import NSPasteboard
    return NSPasteboard.generalPasteboard().stringForType_("public.utf8-plain-text")


def smoke_screenshot_text(run: Run, driver: AXDriver) -> str:
    """截图文字工具回归（套件 1.11.0；PR #181 把编辑框改成真 NSTextView 后的关键行为）。

    链路：发起会话 → 屏幕中间拖选区（同 screenshot-toolbar 阶段 3/4 的坐标）→ 点文字组钮
    （选中高亮 + 76pt，主栏变宽 234 核对到位）→ 选区里点一下 → 出现 AXTextArea 且 AXFocused。
    断言（AX 值为主，工具栏仍靠像素锚定）：
    - 打字进编辑框：按键事件挂 Unicode 串直接落字，不经输入法（CGEventKeyboardSetUnicodeString）
    - 光标是真的：←← 后 AXSelectedTextRange=(2,0)（插入点从末尾回到第 2 个字后），再打 X 落在插入点 →
      你好X世界 且插入点变成 (3,0)
    - ⌘A 全选 = (0,5)；⌘C 复制的是文字（public.utf8-plain-text）且截图会话不结束
    - Esc 只结束编辑：编辑框消失、会话还在、AX 树里没有旧实现的「再按一次退出」提示
    - 切回光标工具，双击那条文字（两次单击，隔 DOUBLE_CLICK_GAP_SECONDS）→ 编辑框重新出现，里面是落稿的文字
    最后点绿色「复制」钮结束会话（收尾走鼠标，同 screenshot-toolbar）。
    剪贴板先存后恢复：⌘C 会覆盖 General pasteboard，finally 里原样写回。
    """
    width, height = _main_display_size()
    pid = driver.pid
    saved_clipboard = _pasteboard_snapshot()
    frames: list[str] = []
    highlight_default = highlight_widened = None
    typed = copied = selected = None

    def _locate(frame, stage: str, expect_widened: bool):
        highlight, record = _locate_toolbar(frame, stage, height, expect_widened)
        assert record[0] + RECORD_TO_RIGHT_EDGE <= 1432 + 2, f"{stage}: 主栏右端出屏（录制钮 {record[0]:.0f}）"
        return highlight, record

    def _editor_value() -> str | None:
        fields = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)
        return fields[0]["value"] if fields else None

    try:
        # ⚠️ 触发方式勿改（同 smoke_screenshot_toolbar；2026-10-22 重构曾误删触发行，套件永远
        # "overlay did not appear"）：从状态菜单发起截图会话
        _press_status_menu_item("捕获屏幕截图")
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and _overlay_window_count(pid) == 0:
            time.sleep(0.05)
        assert _overlay_window_count(pid) > 0, "screenshot overlay did not appear"
        time.sleep(1.0)

        # 屏幕中间选区：两种宽度都放得下，主栏不被钳制，_locate_toolbar 核对得上
        _drag_overlay(*SCREENSHOT_TEXT_SELECTION)
        p_default = _snap_overlay(run, "text_default", prefix="screenshot-text")
        highlight_default, record_default = _locate(p_default, "文字用例默认态", expect_widened=False)
        frames.append(Path(p_default).name)
        _annotate_toolbar_frame(p_default, [
            (f"hi {highlight_default[0]:.0f},{highlight_default[1]:.0f}",
             (highlight_default[0], highlight_default[1]), (0, 255, 255)),
            (f"rec {record_default[0]:.0f},{record_default[1]:.0f}",
             (record_default[0], record_default[1]), (255, 60, 60)),
        ])

        # 点文字组钮（光标钮高亮右侧 +76pt），主栏变宽核对选中真的切过去了
        text_button_x = highlight_default[0] + TEXT_GROUP_OFFSET
        _click_overlay(text_button_x, highlight_default[1])
        p_widened = _snap_overlay(run, "text_tool_selected", prefix="screenshot-text")
        highlight_widened, record_widened = _locate(p_widened, "文字用例换文字工具后", expect_widened=True)
        frames.append(Path(p_widened).name)
        _annotate_toolbar_frame(p_widened, [
            (f"hi {highlight_widened[0]:.0f},{highlight_widened[1]:.0f}",
             (highlight_widened[0], highlight_widened[1]), (0, 255, 255)),
            (f"rec {record_widened[0]:.0f},{record_widened[1]:.0f}",
             (record_widened[0], record_widened[1]), (255, 60, 60)),
        ])

        # 选区里点一下 → 编辑框出现且拿到焦点（真的 NSTextView，AX 角色 AXTextArea/AXTextField）
        _click_overlay(*SCREENSHOT_TEXT_AT)
        field = _wait_screenshot_text_field(pid, SCREENSHOT_TEXT_SELECTION, SCREENSHOT_TEXT_TIMEOUT_SECONDS)
        assert field["role"] in SCREENSHOT_TEXT_EDITOR_ROLES, \
            f"编辑框的 AX 角色是 {field['role']}（应为 AXTextArea/AXTextField）frame={field['frame']}"

        # 打字：每字一个挂 Unicode 串的按键事件（keycode 0 占位，Unicode 串才是真内容）
        for char in "你好世界":
            _key_event(SCREENSHOT_TEXT_KEY_A, chars=char)
            time.sleep(0.05)
        time.sleep(0.25)
        typed = _editor_value()
        assert typed == "你好世界", f"打字没进编辑框：AXValue={typed!r}（应为 '你好世界'）"

        # 光标是真的：←← 把插入点挪到第 3 个字后，打 X 落在插入点而不是末尾
        for _ in range(2):
            _key_event(SCREENSHOT_TEXT_KEY_LEFT)
            time.sleep(0.12)
        caret = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)[0]["selected"]
        assert caret == (2, 0), f"←← 之后插入点没有从末尾回到第 2 个字后：AXSelectedTextRange={caret}（应为 (2, 0)）"
        _key_event(SCREENSHOT_TEXT_KEY_A, chars="X")
        time.sleep(0.25)
        typed = _editor_value()
        assert typed == "你好X世界", f"打字没落在插入点：AXValue={typed!r}（应为 '你好X世界'，落在末尾 = 光标是假的）"
        caret_after = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)[0]["selected"]
        assert caret_after == (3, 0), f"打完 X 插入点应跟着前移：AXSelectedTextRange={caret_after}（应为 (3, 0)）"
        p_typed = _snap_overlay(run, "text_typed", prefix="screenshot-text")
        frames.append(Path(p_typed).name)

        # ⌘A 全选；⌘C 复制的是文字且会话不结束
        _key_event(SCREENSHOT_TEXT_KEY_A, flags=SCREENSHOT_TEXT_CMD_FLAG)
        time.sleep(0.15)
        selected = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)[0]["selected"]
        assert selected == (0, 5), f"⌘A 全选范围不对：AXSelectedTextRange={selected}（应为 (0, 5)，'你好X世界' 共 5 字）"
        p_select_all = _snap_overlay(run, "text_select_all", prefix="screenshot-text")
        frames.append(Path(p_select_all).name)
        _key_event(SCREENSHOT_TEXT_KEY_C, flags=SCREENSHOT_TEXT_CMD_FLAG)
        time.sleep(0.5)
        copied = _pasteboard_plain_text()
        assert copied == "你好X世界", f"⌘C 复制到剪贴板的是 {copied!r}（public.utf8-plain-text 应为 '你好X世界'）"
        assert _overlay_window_count(pid) > 0, \
            f"⌘C 之后截图会话被关掉了（遮罩窗口 {_overlay_window_count(pid)} 个，应 > 0）"

        # Esc = 结束编辑、保留文字，会话不结束；旧实现会弹「再按一次退出」
        _key_event(SCREENSHOT_TEXT_KEY_ESC)
        time.sleep(0.5)
        deadline = time.monotonic() + 1.5
        remaining = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)
        while remaining and time.monotonic() < deadline:
            time.sleep(0.15)
            remaining = _screenshot_text_fields(pid, SCREENSHOT_TEXT_SELECTION)
        assert not remaining, f"Esc 后编辑框还在（应已结束编辑）：{remaining}"
        assert _overlay_window_count(pid) > 0, \
            f"Esc 把截图会话也退出了（旧行为；遮罩窗口 {_overlay_window_count(pid)} 个，应 > 0）"
        toast = _find_ax_text(pid, "再按一次退出")
        assert toast is None, f"Esc 弹出了旧实现的「再按一次退出」提示：{toast!r}（新行为：Esc 只结束编辑，不弹退出提示）"
        p_committed = _snap_overlay(run, "text_committed", prefix="screenshot-text")
        frames.append(Path(p_committed).name)

        # 切回光标工具（主栏左缘锚定不动），双击那条文字 → 编辑框重新出现
        cursor_x = highlight_widened[0] - TEXT_GROUP_OFFSET
        _click_overlay(cursor_x, highlight_widened[1])
        _double_click_overlay(SCREENSHOT_TEXT_AT[0] + 8, SCREENSHOT_TEXT_AT[1] + 8)
        reopened = _wait_screenshot_text_field(pid, SCREENSHOT_TEXT_SELECTION, SCREENSHOT_TEXT_TIMEOUT_SECONDS)
        reopened_value = reopened["value"]
        assert reopened_value == "你好X世界", \
            f"双击后编辑框里是 {reopened_value!r}（应为刚才落稿的 '你好X世界'）frame={reopened['frame']}"
        _key_event(SCREENSHOT_TEXT_KEY_ESC)   # 再结束一次编辑，回到纯选区
        time.sleep(0.5)

        # 收尾：双击重新编辑会把工具切回文字工具，结束编辑不切回，所以此刻主栏仍是变宽态。
        # 左缘锚定不动，直接用前面量到的变宽态录制钮定位绿色「复制」钮（录制钮左侧 45pt）结束会话
        p_final = _snap_overlay(run, "text_after_reedit", prefix="screenshot-text")
        frames.append(Path(p_final).name)
        _click_overlay(record_widened[0] - 45, record_widened[1])
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline and _overlay_window_count(pid) != 0:
            time.sleep(0.05)
        assert _overlay_window_count(pid) == 0, \
            f"点复制后截图遮罩没有收起（还剩 {_overlay_window_count(pid)} 个窗口）"
    finally:
        # 会话没收干净（断言中途红了）就按两个可能的主栏宽度补一下复制钮，别把遮罩留给后面的用例；
        # 补救失败只打印，不盖住原始失败
        try:
            if _overlay_window_count(pid) > 0 and highlight_default is not None:
                _click_overlay(highlight_default[0] + RECORD_OFFSET_DEFAULT - 45, highlight_default[1])
            if _overlay_window_count(pid) > 0 and highlight_widened is not None:
                _click_overlay(highlight_widened[0] + RECORD_OFFSET_WIDENED - 45, highlight_widened[1])
            if _overlay_window_count(pid) > 0:
                print(f"[screenshot-text] 会话没收干净（遮罩窗口 {_overlay_window_count(pid)} 个）", file=sys.stderr)
        except Exception as cleanup_exc:
            print(f"[screenshot-text] 收尾补救失败：{cleanup_exc}", file=sys.stderr)
        _pasteboard_restore(saved_clipboard)

    select_all = f"({selected[0]},{selected[1]})" if selected else "unread"
    return (f"typed={typed} selectAll={select_all} copied={copied} escKeptSession=true "
            f"doubleClickReopened=true frames={','.join(frames)}")


BALL_SIZE = (BALL_WINDOW_WIDTH_RANGE, BALL_WINDOW_HEIGHT_RANGE)


def find_frame_of_size(frames, size):
    """第一个尺寸落在 size = ((宽下限, 宽上限), (高下限, 高上限)) 内的 [x, y, w, h]；没有就 None。"""
    return window_of_size(frames, size[0], size[1])


def _wait_windows(driver: AXDriver, want, gone=None, timeout: float = WINDOW_RESTORE_TIMEOUT_SECONDS):
    """等到 on-screen 列表里出现尺寸落在 want 的窗口、且尺寸落在 gone 的窗口（如果有）消失；
    返回那个窗口的 frame，超时返回 None。"""
    deadline = time.monotonic() + timeout
    frame = None
    while True:
        frames = [w["frame"] for w in driver.windows()]
        frame = find_frame_of_size(frames, want)
        if frame is not None and (gone is None or find_frame_of_size(frames, gone) is None):
            return frame
        if time.monotonic() >= deadline:
            return None
        time.sleep(0.1)


def _check_ball_restore(run: Run, driver: AXDriver, width: float, height: float, panel_before,
                        start_session, end_session_by_copy, ball_back) -> dict:
    main_size = (MAIN_PANEL_WIDTH_RANGE, MAIN_PANEL_HEIGHT_RANGE)
    dot, dot_source = _find_shrink_dot(driver, panel_before, run, width, height)
    _click_overlay(dot[0], dot[1])                      # 真鼠标点黄点
    ball_before = _wait_windows(driver, BALL_SIZE, gone=main_size)
    if ball_before is None:
        raise RuntimeError(f"点「{SHRINK_DOT_HELP}」({dot[0]:.0f},{dot[1]:.0f}, 来源 {dot_source}) 后没有出现 "
                           f"{BALL_WINDOW_WIDTH_RANGE[0]}-{BALL_WINDOW_WIDTH_RANGE[1]} 的浮球窗口; cgwindows={driver.windows()}")
    if not (0 <= ball_before[0] and ball_before[0] + ball_before[2] <= width
            and 0 <= ball_before[1] and ball_before[1] + ball_before[3] <= height):
        raise RuntimeError(f"浮球窗口不在主屏范围内，像素层拍不到它: frame={ball_before} display={width:.0f}x{height:.0f}")
    time.sleep(0.8)                                     # 形变动画走完、指针离开后球回到 0.8 不透明度
    shots = []
    detail = ""
    body_failed = True
    try:
        baseline = _capture_display_frame(run, "screenshot-toolbar-restore-ball-before", (width, height))
        scale = shot_scale(baseline, width)
        ball_yellow_before, ball_centroid_before = yellow_fill(baseline, ball_before, scale)
        invalid = ball_pixel_problems(ball_before, ball_yellow_before, ball_centroid_before,
                                      ball_yellow_before, ball_centroid_before)
        if invalid:
            raise RuntimeError(f"缩到浮球后的标定帧无效：{'；'.join(invalid)}; frame={ball_before} shot={baseline.name}")
        crop_to_panel(baseline, ball_before, scale, display_size=(width, height), margin_pt=16)
        shots.append(baseline.name)

        start_session()
        _drag_overlay(420, 300, 760, 480)
        frame = _snap_overlay(run, "stage5_ball")
        _, record = _locate_toolbar(frame, "浮球态默认态", height, expect_widened=False)
        end_session_by_copy(record)
        shots.append(ball_back("ball-1", ball_before, ball_yellow_before, ball_centroid_before))
        body_failed = False
    finally:
        # 收尾：真鼠标点浮球中心展开回主面板。断言已经失败时不能盖掉真正的失败原因；
        # 断言都过了但收不回来则判红——否则下一轮冒烟会在浮球态启动，后面的用例全部连坐。
        try:
            restored = _expand_ball(driver, ball_before, main_size)
            detail = f"已展开回主面板 {restored[2]:.0f}x{restored[3]:.0f}@({restored[0]:.0f},{restored[1]:.0f})"
            if not frames_match(restored, panel_before, FRAME_TOLERANCE_PT):
                detail += "（注意：展开后的位置和会话前的主面板不一致）"
            shot = _capture_display_frame(run, "screenshot-toolbar-restore-expanded", (width, height))
            crop_to_panel(shot, restored, shot_scale(shot, width), display_size=(width, height))
            shots.append(shot.name)
        except Exception as exc:  # noqa: BLE001
            detail = f"收尾展开浮球失败: {type(exc).__name__}: {exc}"
            print(f"[ball-restore] {detail}", file=sys.stderr)
            if not body_failed:
                raise RuntimeError(f"{detail}（浮球会话的三层断言都过了，但没能展开回主面板）; cgwindows={driver.windows()}") from exc
    return {"shots": shots, "detail": f"浮球（黄点来源 {dot_source}）{detail}"}


def _expand_ball(driver: AXDriver, ball_before, main_size) -> list:
    centre = (ball_before[0] + ball_before[2] / 2, ball_before[1] + ball_before[3] / 2)
    # 先悬停再点：后台浮球的第一下点击会被当成激活点击吃掉（见 BALL_EXPAND_HOVER_SECONDS）
    _move_cursor(*centre)
    time.sleep(BALL_EXPAND_HOVER_SECONDS)
    _click_overlay(*centre)
    restored = _wait_windows(driver, main_size, gone=BALL_SIZE)
    if restored is None:
        raise RuntimeError(f"指针在浮球中心停了 {BALL_EXPAND_HOVER_SECONDS:.1f} 秒再点，主面板还是没有回来; "
                           f"cgwindows={driver.windows()}")
    return restored



def dark_band_right(path, width, row_cy):
    """主栏暗带右端（逻辑pt）：从行右端向左找最后一个暗像素（壁纸噪点免疫）"""
    from PIL import Image
    im = Image.open(path).convert("RGB"); W, H = im.size; px = im.load()
    scale = W / 1440.0
    Y = int(row_cy * H / 900)
    Y = max(0, min(Y, H - 1))
    for X in range(W - 2, 0, -2):
        r, g, b = px[X, Y]
        if r < 110 and g < 110 and b < 130:
            return X / scale
    return None


def decode(path):
    """行带内蓝钮（选中组高亮）/红钮（录制）聚类定位：{"B": [(x,y,w)…], "R": […]}
    坐标为输入截图像素（管线约定 1366 宽，见 _snap_overlay 的归一化）。
    红 R 分支曾被简化丢弃（只剩 B），触发线 2026-11-20 恢复后 suite 的
    d1["R"] 访问第一次跑到、以 KeyError 暴露。"""
    from PIL import Image
    im = Image.open(path).convert("RGB"); W, H = im.size; px = im.load()
    scale = W / 1440.0
    def classify(r, g, b):
        # 蓝阈值按选中组高亮的实测色定（themeOverlaySelected ≈ (60,89,184)，2026-11-27）：
        # 旧阈值 b>185 恰好漏掉它，蓝簇就只剩右侧的钉图钮
        if b > 160 and r < 80 and 70 < g < 150: return "B"
        if r > 170 and 40 < g < 130 and b < 110: return "R"
        return None
    cells = {}
    for y in range(0, H, 2):
        for x in range(int(150 * scale), W, 2):
            color = classify(*px[x, y])
            if color:
                cells.setdefault((x // 14, y // 14, color), []).append((x, y))
    found = {"B": [], "R": []}
    for color in ("B", "R"):
        color_cells = {k: v for k, v in cells.items() if k[2] == color}
        visited = set(); res = []
        for k in list(color_cells):
            if k in visited: continue
            stack = [k]; group = []
            while stack:
                c = stack.pop()
                if c in visited or c not in color_cells: continue
                visited.add(c); group += color_cells[c]
                for dx in (-1, 0, 1):
                    for dy in (-1, 0, 1): stack.append((c[0] + dx, c[1] + dy, color))
            if len(group) < 20: continue
            xs = [p[0] / scale for p in group]; ys = [p[1] / scale for p in group]
            w = max(xs) - min(xs)
            # 宽度窗按色区分：蓝=选中组整钮（~28pt）；红=v1.4.0 工具栏 token 化后的
            # 录制小圆点（实测 ~10pt，2026-11-20），18 下限会把它整簇拒掉
            lo = 6 if color == "R" else 18
            if lo <= w <= 50: res.append((sum(xs)/len(xs), sum(ys)/len(ys), w))
        found[color] = sorted(res, key=lambda t: t[0])
    return found


def append_timeline(run_dir: Path, event: str, data: dict | None = None) -> None:
    row = {"timestamp": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"), "event": event, **(data or {})}
    with (run_dir / "timeline.jsonl").open("a") as f:
        f.write(json.dumps(row, ensure_ascii=False) + "\n")


def assert_production_process_untouched() -> str:
    production = []
    if NSWorkspace is not None:
        production = [str(app.processIdentifier()) for app in NSWorkspace.sharedWorkspace().runningApplications() if app.bundleIdentifier() == "com.quitenote.app"]
    return "production pids: " + (",".join(production) or "none")

def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-dir", type=Path, required=True)
    parser.add_argument("--app-path", type=Path)
    parser.add_argument("--app-pid", type=int)
    parser.add_argument("--suites", nargs="+", required=True)
    parser.add_argument("--evidence", choices=("fast", "full"), default="fast")
    args = parser.parse_args()

    recorder = None
    run = Run(args.run_dir, args.evidence, planned=1 + len(args.suites))
    try:
        recorder = ScreenRecorder(args.run_dir)
        run.video_recorder = recorder
        run.record("permissions.accessibility", validate_accessibility)
        try:
            driver = AXDriver(args.app_pid or app_pid())
        except Exception as exc:
            run.record("launch.app", lambda: (_ for _ in ()).throw(RuntimeError(str(exc))))
            return 1

        global driver_global, app_path_global
        driver_global = driver
        app_path_global = args.app_path

        suite_map = {
            "launch": lambda: smoke_launch(run, driver),
            "flash-notes": lambda: smoke_flash_notes(run, driver),
            "clipboard": lambda: smoke_clipboard(run, driver),
            "launcher": lambda: smoke_launcher(run, driver),
            "settings": lambda: smoke_settings(run, driver),
            "devcore": lambda: smoke_devcore(run, driver),
            "quick-entry": lambda: smoke_quick_entry(run, driver),
            "shortcuts-actions": lambda: smoke_shortcuts_actions(run, driver),
            "screenshot-toolbar": lambda: smoke_screenshot_toolbar(run, driver),
            "screenshot-text": lambda: smoke_screenshot_text(run, driver),
            "cleanup": lambda: smoke_cleanup(run, driver),
        }
        for suite in args.suites:
            append_timeline(args.run_dir, "suite.start", {"name": suite})
            run.record(suite, suite_map.get(suite, lambda: (_ for _ in ()).throw(RuntimeError(f"unknown suite: {suite}"))))
            append_timeline(args.run_dir, "suite.end", {"name": suite})
    finally:
        video_evidence = recorder.stop() if recorder else ""
        append_timeline(args.run_dir, "video.stop", {"evidence": video_evidence})
        if not video_evidence or video_evidence.endswith(".unavailable.txt"):
            run.results.append(Step("evidence.capture", "BLOCKED", 0, reason="No readable video or timestamped window frames"))
        run.planned = None  # 收尾：这份就是结论
        run.write()

    report = json.loads((args.run_dir / "report.json").read_text())
    if report["status"] == "PASS":
        return 0
    return 3 if report["status"] == "BLOCKED" else 1


if __name__ == "__main__":
    sys.exit(main())

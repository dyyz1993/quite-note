#!/usr/bin/env python3
"""Manual test Mac preflight. No screenshots, keystrokes, titles or permission prompts."""

import json
import sys
import time
from pathlib import Path

import check_host_idle as idle

FINDER_NAMES = {"Finder", "访达"}


def finder_counts(windows, attribute):
    counts = dict(standard=0, minimized=0, other=0, modal=0, minimizable=0)
    candidates = []
    for window in windows:
        minimized = attribute(window, "AXMinimized")
        if minimized:
            counts["minimized"] += 1
            continue
        modal = attribute(window, "AXModal")
        if (modal or attribute(window, "AXSheets")
                or attribute(window, "AXRole") == "AXSheet"
                or attribute(window, "AXSubrole") in ("AXDialog", "AXSystemDialog")):
            counts["modal"] += 1
            continue
        if (attribute(window, "AXRole") != "AXWindow"
                or attribute(window, "AXSubrole") != "AXStandardWindow"):
            counts["other"] += 1
            continue
        counts["standard"] += 1
        button = attribute(window, "AXMinimizeButton")
        # A missing AX value is unknown, not an explicit false.
        if (minimized is not None and modal is not None and button
                and attribute(button, "AXEnabled") and not attribute(window, "AXFullScreen")):
            candidates.append(window)
    counts["minimizable"] = len(candidates)
    return counts, candidates


def matches_visible_window(windows, pid, frame):
    """Match AX and the single blocking CG window, without logging either frame."""
    if not frame or len(frame) != 4:
        return False
    blocking = [w for w in windows if idle.foreign_windows(
        owners_allowed=idle.ALLOWED_OWNERS - FINDER_NAMES, enumerate_windows=lambda: [w])]
    if len(blocking) != 1:
        return False
    window = blocking[0]
    if window.get("kCGWindowOwnerPID") != pid or window.get("kCGWindowOwnerName") not in FINDER_NAMES:
        return False
    bounds = window["kCGWindowBounds"]
    return all(key in bounds and abs(bounds[key] - value) <= 2
               for key, value in zip(("X", "Y", "Width", "Height"), frame))


def inspect(minimize=False):
    if idle.idle_seconds() < 120:
        return {"idle": False}
    foreign = idle.foreign_windows(owners_allowed=idle.ALLOWED_OWNERS - FINDER_NAMES)
    result = {"idle": True, "visible": sum(foreign.values()),
              "finder": sum(foreign.get(name, 0) for name in FINDER_NAMES)}
    if result["finder"] != 1 or result["visible"] != 1:
        return result

    from AppKit import NSWorkspace
    from ApplicationServices import AXIsProcessTrusted, AXUIElementSetAttributeValue
    from computer_use_smoke import AXDriver

    workspace = NSWorkspace.sharedWorkspace()
    app = workspace.frontmostApplication()
    result["finder_front"] = bool(app and app.bundleIdentifier() == idle.DESKTOP_BUNDLE)
    result["ax_trusted"] = bool(AXIsProcessTrusted())
    if not (result["finder_front"] and result["ax_trusted"]):
        return result

    driver = AXDriver(app.processIdentifier())
    counts, candidates = finder_counts(driver.ax_window_elements(), lambda w, key: driver.attribute(key, w))
    result.update(counts)
    if len(candidates) != 1 or counts["standard"] != 1 or counts["modal"]:
        return result
    target = candidates[0]
    windows = idle.CGWindowListCopyWindowInfo(idle.kCGWindowListOptionOnScreenOnly, idle.kCGNullWindowID)
    result["matched"] = matches_visible_window(windows or [], driver.pid, driver.bounding_frame(target))
    if not minimize or not result["matched"]:
        return result
    # Recheck immediately. Avoid focus changes, close buttons, and any synthetic input.
    if workspace.frontmostApplication() != app or idle.idle_seconds() < 120:
        return result
    result["did_minimize"] = AXUIElementSetAttributeValue(target, "AXMinimized", True) == 0
    if result["did_minimize"]:
        time.sleep(1)
        result["clear"] = not idle.foreign_windows(owners_allowed=idle.ALLOWED_OWNERS - FINDER_NAMES)
    return result


if __name__ == "__main__":
    minimize = sys.argv[2:] == ["minimize"]
    result = inspect(minimize)
    message = json.dumps(result, sort_keys=True)
    if len(sys.argv) == 1:
        print(message)
    else:
        Path(sys.argv[1]).write_text(message + "\n")

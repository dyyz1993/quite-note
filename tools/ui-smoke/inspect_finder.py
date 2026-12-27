#!/usr/bin/env python3
"""Manual idle-check diagnostics. Never request access, read titles or capture the screen."""

import json
import sys
from pathlib import Path

import check_host_idle as idle


def finder_counts(windows, attribute):
    counts = dict(standard=0, minimized=0, other=0, modal=0, minimizable=0)
    for window in windows:
        if attribute(window, "AXMinimized"):
            counts["minimized"] += 1
            continue
        if attribute(window, "AXModal") or attribute(window, "AXSheets"):
            counts["modal"] += 1
            continue
        if (attribute(window, "AXRole") != "AXWindow"
                or attribute(window, "AXSubrole") != "AXStandardWindow"):
            counts["other"] += 1
            continue
        counts["standard"] += 1
        button = attribute(window, "AXMinimizeButton")
        if button and attribute(button, "AXEnabled"):
            counts["minimizable"] += 1
    return counts


def inspect():
    seconds = idle.idle_seconds()
    if seconds < 120:
        return {"idle": False}
    foreign = idle.foreign_windows(owners_allowed=idle.ALLOWED_OWNERS - {"Finder"})
    result = {"idle": True, "visible": sum(foreign.values()),
              "finder": sum(foreign.get(name, 0) for name in ("Finder", "访达"))}
    if not result["finder"] or result["visible"] != result["finder"]:
        return result

    from AppKit import NSWorkspace
    from ApplicationServices import AXIsProcessTrusted, AXUIElementCopyAttributeValue, AXUIElementCreateApplication

    def attribute(element, name):
        error, value = AXUIElementCopyAttributeValue(element, name, None)
        return value if not error else None

    app = NSWorkspace.sharedWorkspace().frontmostApplication()
    result["finder_front"] = bool(app and app.bundleIdentifier() == idle.DESKTOP_BUNDLE)
    result["ax_trusted"] = bool(AXIsProcessTrusted())
    if result["finder_front"] and result["ax_trusted"]:
        application = AXUIElementCreateApplication(app.processIdentifier())
        windows = attribute(application, "AXWindows")
        if windows is not None:
            result.update(finder_counts(windows, attribute))
    return result


if __name__ == "__main__":
    message = "Window counts: " + json.dumps(inspect(), sort_keys=True)
    if len(sys.argv) == 1:
        print(message)
    else:
        Path(sys.argv[1]).write_text(message + "\n")

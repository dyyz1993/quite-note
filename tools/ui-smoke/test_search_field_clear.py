#!/usr/bin/env python3
"""冒烟 driver 里「收尾动作的结果要来自回读」的自测（clear_search_field）。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_search_field_clear.py' -v

不碰辅助功能、不截屏：driver 和 AX 快照都是假的。坏样本是 2026-12-05 的实物——AX 写入返回成功、
SwiftUI 的搜索框却没变，旧代码照样在报告里写 cleared（账本 ERR-20261206-002）。
"""
import importlib.util
import sys
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "computer_use_smoke", Path(__file__).resolve().parent / "computer_use_smoke.py")
smoke = importlib.util.module_from_spec(spec)
# 模块里有 `from __future__ import annotations` + dataclass：exec 之前要先登记进 sys.modules，否则 3.14 上会炸
sys.modules["computer_use_smoke"] = smoke
try:
    spec.loader.exec_module(smoke)
except Exception as import_error:             # 只在导入不了 driver 的环境里走到（没装 PyObjC 等）
    smoke = None
    IMPORT_ERROR = import_error

TOKEN = "QNUI_SMOKE_TOKEN"


class FakeDriver:
    """set_value 记下调用；takes_effect=False 模拟 2026-12-05 的实物：AX 返回成功但界面没变。"""

    def __init__(self, takes_effect):
        self.takes_effect = takes_effect
        self.calls = []

    def set_value(self, ref, value):
        self.calls.append((ref, value))
        if not self.takes_effect:
            return
        for entry in self.entries:
            if entry.get("ref") == ref:
                entry["value"] = value


def entries_with(value):
    return [{"role": "AXTextField", "value": value, "title": "", "desc": "", "ref": "search-field"},
            {"role": "AXStaticText", "value": "别的节点", "title": "", "desc": "", "ref": "other"}]


@unittest.skipIf(smoke is None, f"导入不了冒烟 driver：{IMPORT_ERROR if smoke is None else ''}")
class ClearSearchFieldTests(unittest.TestCase):
    def setUp(self):
        if smoke is None:
            self.skipTest(f"导入不了冒烟 driver：{IMPORT_ERROR}")

    def run_clear(self, takes_effect, entries):
        driver = FakeDriver(takes_effect)
        driver.entries = entries
        # 第二次快照（回读）由 driver 改过 / 没改过的 entries 决定
        text = smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries)
        return text, driver

    def test_report_says_cleared_only_when_the_field_is_really_empty(self):
        text, driver = self.run_clear(True, entries_with(TOKEN))
        self.assertEqual(text, "cleared")
        self.assertEqual(driver.calls, [("search-field", "")])
        self.assertEqual(driver.entries[0]["value"], "")

    def test_ax_write_that_does_not_take_is_reported_honestly(self):
        # 坏样本：旧代码在这种情况下写的是 cleared
        text, driver = self.run_clear(False, entries_with(TOKEN))
        self.assertEqual(text, "left as is (the field still holds the query)")
        self.assertEqual(driver.calls, [("search-field", "")])        # 的确试过一次

    def test_nothing_to_clear(self):
        text, driver = self.run_clear(True, entries_with(""))
        self.assertEqual(text, "left as is")
        self.assertEqual(driver.calls, [])

    def test_only_the_exact_token_field_is_touched(self):
        other = [{"role": "AXTextField", "value": TOKEN + "x", "title": "", "desc": "", "ref": "other-field"}]
        text, driver = self.run_clear(True, other)
        self.assertEqual(text, "left as is")
        self.assertEqual(driver.calls, [])


if __name__ == "__main__":
    unittest.main()

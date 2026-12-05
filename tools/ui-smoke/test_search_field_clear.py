#!/usr/bin/env python3
"""冒烟 driver 里「收尾动作的结果要来自回读」的自测（clear_search_field / search_field_clear_outcome）。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_search_field_clear.py' -v

不碰辅助功能、不截屏：driver 和 AX 快照都是假的。两个坏样本都是实物：
- 2026-12-05：AX 写入返回成功、搜索框没变，旧代码照样在报告里写 cleared（账本 ERR-20261206-002）；
- 2026-12-06：AX 写入后 0.3 秒回读是空的，几秒后的截图里搜索词又在了——写完立刻回读也不可信
  （账本 ERR-20261206-011），结论要在收尾之后再读一次。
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

    def make(self, takes_effect, entries):
        driver = FakeDriver(takes_effect)
        driver.entries = entries
        return driver

    def test_clear_writes_the_field_that_holds_the_token(self):
        driver = self.make(True, entries_with(TOKEN))
        self.assertTrue(smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries))
        self.assertEqual(driver.calls, [("search-field", "")])

    def test_ax_write_that_does_not_take_is_reported_honestly(self):
        # 坏样本一：AX 返回成功但界面没变
        driver = self.make(False, entries_with(TOKEN))
        smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries)
        self.assertEqual(smoke.search_field_clear_outcome(driver, TOKEN, entries_of=lambda: driver.entries),
                         "left as is (the field still holds the query)")

    def test_token_that_comes_back_after_the_write_is_reported_honestly(self):
        # 坏样本二（2026-12-06 run ui-20261205-191502-174bce89）：写完是空的，下一轮重绘搜索词又回来了。
        # 上一版实现写完 0.3 秒就回读、据此在报告里写 cleared，同一轮的截图里搜索词还在。
        driver = self.make(True, entries_with(TOKEN))
        smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries)
        self.assertEqual(driver.entries[0]["value"], "")            # 刚写完那一刻确实是空的
        driver.entries[0]["value"] = TOKEN                          # 界面重绘，搜索词回来了
        self.assertEqual(smoke.search_field_clear_outcome(driver, TOKEN, entries_of=lambda: driver.entries),
                         "left as is (the field still holds the query)")

    def test_report_says_cleared_only_when_the_field_is_still_empty_afterwards(self):
        driver = self.make(True, entries_with(TOKEN))
        smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries)
        self.assertEqual(smoke.search_field_clear_outcome(driver, TOKEN, entries_of=lambda: driver.entries),
                         "cleared")

    def test_nothing_to_clear(self):
        driver = self.make(True, entries_with(""))
        self.assertFalse(smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries))
        self.assertEqual(driver.calls, [])

    def test_only_the_exact_token_field_is_touched(self):
        other = [{"role": "AXTextField", "value": TOKEN + "x", "title": "", "desc": "", "ref": "other-field"}]
        driver = self.make(True, other)
        self.assertFalse(smoke.clear_search_field(driver, TOKEN, entries_of=lambda: driver.entries))
        self.assertEqual(driver.calls, [])


if __name__ == "__main__":
    unittest.main()

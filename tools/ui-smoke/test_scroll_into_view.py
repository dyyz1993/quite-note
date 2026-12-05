#!/usr/bin/env python3
"""冒烟 driver 里「把折叠区下面的元素滚进内容区」的自测（scroll_entry_into_view）。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_scroll_into_view.py' -v

不碰辅助功能、不截屏：find / frame_of / scroll 都是假的。坏样本是 2026-12-06 的实物——设置页最后一张卡
（服务菜单要勾选一次）静止时完全在折叠区下面，冒烟只在 AX 树里查标题，上线前没有任何一帧拍到过它。
"""
import importlib.util
import sys
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "computer_use_smoke", Path(__file__).resolve().parent / "computer_use_smoke.py")
smoke = importlib.util.module_from_spec(spec)
sys.modules["computer_use_smoke"] = smoke
try:
    spec.loader.exec_module(smoke)
except Exception as import_error:             # 只在导入不了 driver 的环境里走到（没装 PyObjC 等）
    smoke = None
    IMPORT_ERROR = import_error


class FakePage:
    """一张会滚的「页面」：每次 scroll 让目标上移 50pt（2026-12-06 测试机 lab 实测：每次 -5 行滚 50pt）。"""

    def __init__(self, start_y, step=50, stuck=False):
        self.y = start_y
        self.step = step
        self.stuck = stuck
        self.scrolls = []

    def find(self):
        return {"ref": "card"} if self.y is not None else None

    def frame_of(self, entry):
        return (776.0, self.y, 147.0, 19.0) if entry is not None else None

    def scroll(self, x, y, lines):
        self.scrolls.append((x, y, lines))
        if not self.stuck and self.y is not None:
            self.y -= self.step


@unittest.skipIf(smoke is None, f"导入不了冒烟 driver：{IMPORT_ERROR if smoke is None else ''}")
class ScrollIntoViewTests(unittest.TestCase):
    def setUp(self):
        if smoke is None:
            self.skipTest(f"导入不了冒烟 driver：{IMPORT_ERROR}")

    def test_scrolls_until_the_card_is_inside_the_viewport(self):
        # 测试机实物：卡片标题起始 y=956，内容区 175…633（面板 63 + 112 … 63 + 640 - 70）
        page = FakePage(start_y=956.0)
        frame = smoke.scroll_entry_into_view(page.find, page.frame_of, (175, 633), (908, 415), scroll=page.scroll, settle=0)
        self.assertIsNotNone(frame)
        self.assertGreaterEqual(frame[1], 175)
        self.assertLessEqual(frame[1] + frame[3], 633)
        self.assertEqual(len(page.scrolls), 7)                       # 956 → 606：第七次之后进内容区
        self.assertTrue(all(lines == -8 for _, _, lines in page.scrolls))

    def test_page_that_does_not_scroll_is_reported_not_guessed(self):
        page = FakePage(start_y=956.0, stuck=True)
        frame = smoke.scroll_entry_into_view(page.find, page.frame_of, (175, 633), (908, 415), scroll=page.scroll,
                                             max_rounds=5, settle=0)
        self.assertIsNone(frame)
        self.assertEqual(len(page.scrolls), 5)                        # 试满为止，不提前放弃也不死循环

    def test_card_already_visible_needs_no_scroll(self):
        page = FakePage(start_y=306.0)
        frame = smoke.scroll_entry_into_view(page.find, page.frame_of, (175, 633), (908, 415), scroll=page.scroll, settle=0)
        self.assertEqual(frame, (776.0, 306.0, 147.0, 19.0))
        self.assertEqual(page.scrolls, [])

    def test_element_missing_from_the_tree_keeps_trying_then_gives_up(self):
        page = FakePage(start_y=None)
        frame = smoke.scroll_entry_into_view(page.find, page.frame_of, (175, 633), (908, 415), scroll=page.scroll,
                                             max_rounds=3, settle=0)
        self.assertIsNone(frame)

    def test_markers_include_the_services_card_title(self):
        # 标题必须在 AX 树里（存在）；滚进内容区（看见）由 scroll_entry_into_view 负责
        self.assertIn(smoke.QUICK_ENTRY_SERVICES_CARD, smoke.QUICK_ENTRY_SETTINGS_MARKERS)


if __name__ == "__main__":
    unittest.main()

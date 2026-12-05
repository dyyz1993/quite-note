#!/usr/bin/env python3
"""冒烟 driver 里「把折叠区下面的内容滚进内容区」的自测（scroll_entry_into_view）。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_scroll_into_view.py' -v

不碰辅助功能、不截屏：find / frame_of / scroll 都是假的。坏样本都是 2026-12-06 的实物——设置页最后一张卡
（服务菜单要勾选一次）静止时完全在折叠区下面，冒烟只在 AX 树里查标题，上线前没有任何一帧拍到过它；
第一版滚动「标题进来就停」，lab r6 那一帧只拍到卡片开头，状态行还压在 footer 底下。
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
    """一张会滚的「页面」：每次 scroll 让内容上移 step pt（2026-12-06 测试机 lab 实测：每次 -5 行滚 50pt）。

    foot_dy：卡片里最下面那个元素离标题多远（None = AX 树里没有这个元素）。stuck：滚了也不动。
    """

    def __init__(self, start_y, step=50, stuck=False, foot_dy=None, scroll_step=None):
        self.y = start_y
        self.step = step
        self.scroll_step = scroll_step if scroll_step is not None else step   # 页面真实移动量（可以和声称的不一样）
        self.stuck = stuck
        self.foot_dy = foot_dy
        self.scrolls = []

    def find(self):
        return {"ref": "title"} if self.y is not None else None

    def bottom(self):
        return {"ref": "foot"} if self.y is not None and self.foot_dy is not None else None

    def frame_of(self, entry):
        if entry is None or self.y is None:
            return None
        if entry["ref"] == "foot":
            return (776.0, self.y + self.foot_dy, 80.0, 16.0)
        return (776.0, self.y, 147.0, 19.0)

    def scroll(self, x, y, lines):
        self.scrolls.append((x, y, lines))
        if not self.stuck and self.y is not None:
            self.y -= self.scroll_step


def run(page, viewport=(175, 633), **kwargs):
    return smoke.scroll_entry_into_view(page.find, page.frame_of, viewport, (908, 415), scroll=page.scroll, settle=0,
                                        **kwargs)


@unittest.skipIf(smoke is None, f"导入不了冒烟 driver：{IMPORT_ERROR if smoke is None else ''}")
class ScrollIntoViewTests(unittest.TestCase):
    def setUp(self):
        if smoke is None:
            self.skipTest(f"导入不了冒烟 driver：{IMPORT_ERROR}")

    def test_scrolls_until_the_card_is_inside_the_viewport(self):
        # 测试机实物：卡片标题起始 y=956，内容区 175…633（面板 63 + 112 … 63 + 640 - 70）
        page = FakePage(start_y=956.0)
        frame = run(page)
        self.assertIsNotNone(frame)
        self.assertGreaterEqual(frame[1], 175)
        self.assertLessEqual(frame[1] + frame[3], 633)
        self.assertEqual(len(page.scrolls), 7)                       # 956 → 606：第七次之后进内容区
        self.assertTrue(all(lines == -8 for _, _, lines in page.scrolls))

    def test_title_inside_but_what_sits_below_it_is_not_keeps_scrolling(self):
        # lab r6 的实物：标题已经在内容区里（606），卡片下面的状态行还在 footer 底下——要继续滚到它也进来
        page = FakePage(start_y=606.0, foot_dy=150.0)
        frame = run(page, bottom=page.bottom)
        self.assertIsNotNone(frame)
        self.assertEqual(frame[1], 456.0)                             # 606 → 456：三次
        foot = page.frame_of(page.bottom())
        self.assertLessEqual(foot[1] + foot[3], 633)
        self.assertEqual(len(page.scrolls), 3)

    def test_bottom_that_never_arrives_is_reported_not_guessed(self):
        # 页面滚不动、状态行还在下面：连试两轮就停，返回 None（不猜「应该差不多能看见」）
        page = FakePage(start_y=606.0, foot_dy=400.0, stuck=True)
        frame = run(page, bottom=page.bottom)
        self.assertIsNone(frame)
        self.assertEqual(len(page.scrolls), 2)

    def test_bottom_missing_from_the_tree_falls_back_to_the_element_itself(self):
        # 状态读不到、按钮也找不到：只按标题判断（行为和没传 bottom 一样）
        page = FakePage(start_y=606.0, foot_dy=None)
        frame = run(page, bottom=page.bottom)
        self.assertEqual(frame, (776.0, 606.0, 147.0, 19.0))
        self.assertEqual(page.scrolls, [])

    def test_small_real_movement_still_counts_as_scrolling(self):
        # 一次滚动实际只动 10pt（比如到了页底附近）：只要还在动就接着滚，不动了才停
        page = FakePage(start_y=606.0, foot_dy=150.0, scroll_step=10)
        frame = run(page, bottom=page.bottom, max_rounds=40)
        self.assertIsNotNone(frame)
        self.assertEqual(len(page.scrolls), 14)                       # 状态行下沿 606+150+16=772 → 要到 633 以下：(772-633)/10

    def test_page_that_does_not_scroll_is_reported_not_guessed(self):
        page = FakePage(start_y=956.0, stuck=True)
        frame = run(page, max_rounds=5)
        self.assertIsNone(frame)
        self.assertEqual(len(page.scrolls), 2)                        # 连续两轮位置不变就停，不死循环也不试满

    def test_card_already_visible_needs_no_scroll(self):
        page = FakePage(start_y=306.0)
        frame = run(page)
        self.assertEqual(frame, (776.0, 306.0, 147.0, 19.0))
        self.assertEqual(page.scrolls, [])

    def test_element_scrolled_past_the_top_gives_up_without_scrolling_further(self):
        page = FakePage(start_y=100.0)                                # 标题在内容区上沿（175）之上
        frame = run(page)
        self.assertIsNone(frame)
        self.assertEqual(page.scrolls, [])

    def test_element_missing_from_the_tree_keeps_trying_then_gives_up(self):
        page = FakePage(start_y=None)
        frame = run(page, max_rounds=3)
        self.assertIsNone(frame)
        self.assertEqual(len(page.scrolls), 3)

    def test_markers_include_the_services_card_title(self):
        # 标题必须在 AX 树里（存在）；滚进内容区（看见）由 scroll_entry_into_view 负责
        self.assertIn(smoke.QUICK_ENTRY_SERVICES_CARD, smoke.QUICK_ENTRY_SETTINGS_MARKERS)


if __name__ == "__main__":
    unittest.main()

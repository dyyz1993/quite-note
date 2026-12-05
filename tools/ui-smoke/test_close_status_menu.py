"""`quick-entry` 开头先收状态菜单（`_close_status_menu`）。

起因（2026-12-06，测试机 lab r5）：只跑 launch + quick-entry 时 launch 把状态菜单留着，
quitenote://save 发出去等满 6 秒主面板里没有记录、App 日志没有收件行；全量顺序里前面的用例
点过空桌面，所以 CI 上一直是绿的。用假的 driver / 点击函数把三条路各走一遍。
"""
import re
import sys
import unittest
from contextlib import ExitStack
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import computer_use_smoke as smoke  # noqa: E402


class FakeMenuDriver:
    """attribute() 照 `_status_menu_open` 的三步取值：没开 → 每一步都是空；开 → 每一步都有一个孩子。"""

    def __init__(self, open_: bool, closes_after_clicks=1):
        self.is_open = open_
        self.closes_after_clicks = closes_after_clicks  # None = 点了也不收
        self.clicks = 0

    def clicked(self, x, y):
        self.clicks += 1
        if self.closes_after_clicks is not None and self.clicks >= self.closes_after_clicks:
            self.is_open = False

    def attribute(self, name, element=None):
        return ["child"] if self.is_open else []


def close(driver, reason="why", monotonic=None):
    """在假的主屏尺寸 / 点击 / 时钟下跑一次 `_close_status_menu`，返回它的结果。"""
    with ExitStack() as stack:
        stack.enter_context(mock.patch.object(smoke, "_main_display_size", return_value=(1440, 900)))
        click = stack.enter_context(mock.patch.object(smoke, "_click_overlay", side_effect=driver.clicked))
        stack.enter_context(mock.patch.object(smoke.time, "sleep", lambda seconds: None))
        if monotonic is not None:
            stack.enter_context(mock.patch.object(smoke.time, "monotonic", side_effect=monotonic))
        result = smoke._close_status_menu(driver, reason)
    return result, click


class CloseStatusMenuTests(unittest.TestCase):
    def test_menu_already_closed_clicks_nothing(self):
        driver = FakeMenuDriver(open_=False)
        result, click = close(driver)
        self.assertFalse(result)
        self.assertEqual(click.call_count, 0)

    def test_open_menu_is_clicked_on_the_neutral_desktop_spot_until_it_closes(self):
        driver = FakeMenuDriver(open_=True, closes_after_clicks=1)
        result, click = close(driver)
        self.assertTrue(result)
        click.assert_called_once_with(smoke.SIDEBAR_HOVER_PARK_X, 450.0)  # 左缘那个空桌面点，屏幕中线

    def test_menu_that_refuses_to_close_fails_with_the_reason(self):
        driver = FakeMenuDriver(open_=True, closes_after_clicks=None)
        with self.assertRaises(RuntimeError) as caught:
            close(driver, reason="the quitenote:// event would not be delivered",
                  monotonic=[0.0, 0.0, 100.0, 100.0, 100.0, 100.0])
        message = str(caught.exception)
        self.assertIn("status menu stays open after the desktop click", message)
        self.assertIn("the quitenote:// event would not be delivered", message)
        self.assertEqual(driver.clicks, 1)  # 只点一次，不会连点

    def test_quick_entry_closes_the_menu_before_anything_else(self):
        source = Path(smoke.__file__).read_text(encoding="utf-8")
        body = source[source.index("def smoke_quick_entry("):]
        body = body[:re.search(r"(?m)^def ", body[1:]).start() + 1]   # 到下一个顶层 def 为止（函数体里还有嵌套的 def）
        self.assertLess(body.index("_close_status_menu("), body.index("_dismiss_quick_panels("))
        self.assertLess(body.index("_close_status_menu("), body.index("_open_external_url("))
        self.assertIn("closed the status menu an earlier case left open", body)   # 报告里如实写一句
        self.assertIn("if menu_closed", body)


if __name__ == "__main__":
    unittest.main()

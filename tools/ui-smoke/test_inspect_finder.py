import unittest
from unittest.mock import patch

import inspect_finder as inspect


class InspectFinderTests(unittest.TestCase):
    def test_recent_or_unreadable_input_stops_before_window_enumeration(self):
        with patch.object(inspect.idle, "foreign_windows") as windows:
            for seconds in (-1, 0, 119):
                with patch.object(inspect.idle, "idle_seconds", return_value=seconds):
                    self.assertEqual(inspect.inspect(), {"idle": False})
            windows.assert_not_called()

    def test_other_owners_are_counted_without_disclosing_names_or_using_ax(self):
        with patch.object(inspect.idle, "idle_seconds", return_value=120), \
                patch.object(inspect.idle, "foreign_windows", return_value={"访达": 1, "private app": 1}):
            self.assertEqual(inspect.inspect(), {"idle": True, "visible": 2, "finder": 1})

    def test_only_reports_fixed_counters_never_requests_titles(self):
        standard = {"AXModal": False, "AXMinimized": False, "AXRole": "AXWindow", "AXSubrole": "AXStandardWindow",
                    "AXMinimizeButton": {"AXEnabled": True}}
        windows = [standard, {"AXMinimized": True}, {"AXSheets": [1]}, {"AXModal": True}, {}]

        def attribute(element, name):
            self.assertNotIn(name, {"AXTitle", "AXValue", "AXDocument", "AXFilename"})
            return element.get(name)

        self.assertEqual(inspect.finder_counts(windows, attribute)[0],
                         dict(standard=1, minimized=1, other=1, modal=2, minimizable=1))

    def test_only_matching_finder_pid_and_geometry_with_no_other_blockers(self):
        win = {"kCGWindowOwnerName": "访达", "kCGWindowOwnerPID": 52, "kCGWindowLayer": 0,
               "kCGWindowBounds": dict(X=50, Y=40, Width=800, Height=500)}
        frame = (50, 40, 800, 500)
        self.assertTrue(inspect.matches_visible_window([win], 52, frame))
        self.assertFalse(inspect.matches_visible_window([win], 50, frame))
        self.assertFalse(inspect.matches_visible_window([win], 52, (50, 40, 800, 600)))
        self.assertFalse(inspect.matches_visible_window([win, win], 52, frame))
        self.assertFalse(inspect.matches_visible_window([win, dict(win, kCGWindowLayer=23,
                                                                    kCGWindowOwnerName="通知中心")], 52, frame))
        self.assertFalse(inspect.matches_visible_window([dict(win, kCGWindowOwnerName="Other")], 52, frame))

    def test_unknown_and_modal_windows_are_never_candidates(self):
        standard = {"AXRole": "AXWindow", "AXSubrole": "AXStandardWindow", "AXMinimized": False,
                    "AXModal": False, "AXMinimizeButton": {"AXEnabled": True}}
        variants = [dict(standard, **change) for change in ({"AXModal": None}, {"AXMinimized": None},
                    {"AXFullScreen": True}, {"AXModal": True}, {"AXSheets": [1]}, {"AXSubrole": "AXDialog"})]
        self.assertEqual(inspect.finder_counts(variants, dict.get)[1], [])

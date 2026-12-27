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
        standard = {"AXRole": "AXWindow", "AXSubrole": "AXStandardWindow",
                    "AXMinimizeButton": {"AXEnabled": True}}
        windows = [standard, {"AXMinimized": True}, {"AXSheets": [1]}, {"AXModal": True}, {}]

        def attribute(element, name):
            self.assertNotIn(name, {"AXTitle", "AXValue", "AXDocument", "AXFilename"})
            return element.get(name)

        self.assertEqual(inspect.finder_counts(windows, attribute),
                         dict(standard=1, minimized=1, other=1, modal=2, minimizable=1))

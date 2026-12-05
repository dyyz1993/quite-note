"""冒烟报告在跑完之前只能说「进行中」。

起因（2026-12-06）：`Run.write()` 每个用例跑完都重写 report.md / report.json，跑到一半时抬头已经是
`Result: **PASS**`。我在测试机上读到一份 9 / 11 的快照就报了「冒烟 PASS」，最后一行还没跑。
计划用例数没跑满之前，两份报告都写 IN PROGRESS。
"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import computer_use_smoke  # noqa: E402


def make_run(planned):
    run_dir = Path(tempfile.mkdtemp(prefix="qn-report-progress-"))
    (run_dir / "screenshots").mkdir()
    return computer_use_smoke.Run(run_dir, "fast", planned=planned)


def read(run):
    return (
        (run.run_dir / "report.md").read_text(encoding="utf-8"),
        json.loads((run.run_dir / "report.json").read_text(encoding="utf-8")),
    )


class ReportProgressTests(unittest.TestCase):
    def test_snapshot_before_the_last_case_says_in_progress(self):
        run = make_run(planned=3)
        run.record("a", lambda: "ok")
        run.record("b", lambda: "ok")
        md, data = read(run)
        self.assertIn("Result: **IN PROGRESS**", md)
        self.assertIn("已跑 2 / 计划 3 个用例", md)
        self.assertNotIn("Result: **PASS**", md)
        self.assertEqual(data["status"], "IN PROGRESS")
        self.assertEqual(data["planned_cases"], 3)
        # 已经跑完的用例行照常在
        self.assertEqual([r["name"] for r in data["results"]], ["a", "b"])

    def test_all_planned_cases_recorded_gives_the_verdict(self):
        run = make_run(planned=2)
        run.record("a", lambda: "ok")
        run.record("b", lambda: "ok")
        md, data = read(run)
        self.assertIn("Result: **PASS**", md)
        self.assertNotIn("IN PROGRESS", md)
        self.assertEqual(data["status"], "PASS")

    def test_failing_case_in_a_snapshot_is_still_in_progress_and_shows_it(self):
        run = make_run(planned=3)

        def boom():
            raise RuntimeError("status menu dropdown did not open")

        run.record("a", boom)
        md, data = read(run)
        self.assertIn("Result: **IN PROGRESS**", md)
        self.assertIn("FAIL", md)
        self.assertIn("status menu dropdown did not open", md)
        self.assertEqual(data["status"], "IN PROGRESS")
        self.assertEqual(data["results"][0]["status"], "FAIL")

    def test_cleared_plan_gives_the_verdict_with_fewer_results(self):
        # driver 收尾（或起不来提前返回）时计划清掉：这时报告就是结论，哪怕用例没跑满
        run = make_run(planned=3)
        run.record("launch.app", lambda: (_ for _ in ()).throw(RuntimeError("no app")))
        run.planned = None
        run.write()
        md, data = read(run)
        self.assertIn("Result: **FAIL**", md)
        self.assertNotIn("IN PROGRESS", md)
        self.assertEqual(data["status"], "FAIL")
        self.assertIsNone(data["planned_cases"])

    def test_without_a_plan_nothing_changes(self):
        run = make_run(planned=None)
        run.record("a", lambda: "ok")
        md, data = read(run)
        self.assertIn("Result: **PASS**", md)
        self.assertEqual(data["status"], "PASS")

    def test_main_counts_the_cases_and_clears_the_plan_when_it_finishes(self):
        source = Path(computer_use_smoke.__file__).read_text(encoding="utf-8")
        main = source[source.index("def main() -> int:"):]
        self.assertIn("planned=1 + len(args.suites)", main)
        finish = main[main.index("finally:"):]
        self.assertIn("run.planned = None", finish)
        # 清计划必须在最后一次 write 之前
        self.assertLess(finish.index("run.planned = None"), finish.index("run.write()"))


if __name__ == "__main__":
    unittest.main()

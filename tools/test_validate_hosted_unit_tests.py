#!/usr/bin/env python3
"""tools/validate_hosted_unit_tests.py 的自测：仓库里的真 workflow 必须过；把命令 / 镜像 / 通知清单改坏的样本必须红。

    python3 -m unittest discover -s tools -p 'test_validate_hosted_unit_tests.py' -v

为什么要这个护栏：发版的单测跑在托管 macos-15 上、日常的单测只在开发机上跑，2026-12-10 v1.13.0
第一次发版就栽在一条写死开发机字体行高的测试上（issue #185）。test.yml 里加了同镜像的 job 之后，
两条命令分别写在两个 workflow 里——这里证明「改了一边忘另一边」会被拦住。
"""
import copy
import importlib.util
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

TOOLS = Path(__file__).resolve().parent
REPO = TOOLS.parent
SCRIPT = TOOLS / "validate_hosted_unit_tests.py"

spec = importlib.util.spec_from_file_location("validate_hosted_unit_tests", SCRIPT)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)

HOSTED_JOB = guard.HOSTED_JOB
RELEASE_STEP = guard.RELEASE_STEP
HOSTED_STEP = guard.HOSTED_STEP


def step(workflow, job_id, step_name):
    return next(step for step in workflow["jobs"][job_id]["steps"] if step.get("name") == step_name)


def write_repo(root, test_workflow, release_workflow):
    """把两份 workflow 写进一个临时仓库目录，返回它（给 main() 用）。"""
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True)
    (workflows / "test.yml").write_text(yaml.safe_dump(test_workflow, allow_unicode=True, sort_keys=False), encoding="utf-8")
    (workflows / "release.yml").write_text(yaml.safe_dump(release_workflow, allow_unicode=True, sort_keys=False), encoding="utf-8")
    return root


class HostedUnitTestsGuardTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.test_workflow, cls.release_workflow = guard.load(REPO)

    def setUp(self):
        self.test = copy.deepcopy(self.test_workflow)
        self.release = copy.deepcopy(self.release_workflow)

    def problems(self):
        return guard.check(self.test, self.release)

    def test_repo_workflows_pass(self):
        self.assertEqual(self.problems(), [])

    def test_drifted_command_is_caught(self):
        step(self.test, HOSTED_JOB, HOSTED_STEP)["run"] = "swift test"
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("命令不一致", problems[0])

    def test_drifted_release_command_is_caught(self):
        """反向也要拦：有人在发版那边加了个编译开关、忘了 PR 这边。"""
        step(self.release, "release", RELEASE_STEP)["run"] += " -Xswiftc -D -Xswiftc SOMETHING_NEW"
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("命令不一致", problems[0])

    def test_whitespace_and_line_breaks_do_not_count_as_drift(self):
        step(self.test, HOSTED_JOB, HOSTED_STEP)["run"] = "swift test   -Xswiftc -D\n-Xswiftc LEGACY_CI_SDK -Xswiftc -Xfrontend -Xswiftc -solver-expression-time-threshold=1000"
        self.assertEqual(self.problems(), [])

    def test_drifted_image_is_caught(self):
        self.test["jobs"][HOSTED_JOB]["runs-on"] = "macos-14"
        problems = self.problems()
        self.assertEqual(len(problems), 2, problems)          # 和 release、和 release-flavor 各差一处
        self.assertTrue(all("镜像不一致" in problem for problem in problems), problems)

    def test_flavor_image_drift_is_caught(self):
        self.test["jobs"]["release-flavor"]["runs-on"] = "macos-14"
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("release-flavor 是", problems[0])

    def test_image_given_as_list_is_equivalent(self):
        self.test["jobs"][HOSTED_JOB]["runs-on"] = ["macos-15"]
        self.assertEqual(self.problems(), [])

    def test_notify_needs_drift_is_caught(self):
        self.test["jobs"]["feishu-notify"]["needs"] = ["unit-tests", "app-store-flavor", "release-flavor"]
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("needs", problems[0])

    def test_notify_jobs_drift_is_caught(self):
        self.test["jobs"]["feishu-notify"]["with"]["jobs"] = '{"unit-tests":"success"}'
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("jobs", problems[0])

    def test_renamed_step_is_reported(self):
        step(self.test, HOSTED_JOB, HOSTED_STEP)["name"] = "改名了"
        problems = self.problems()
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("读不到", problems[0])

    def test_missing_job_is_reported(self):
        del self.test["jobs"][HOSTED_JOB]
        self.assertEqual(len(self.problems()), 1)

    def test_main_exit_code(self):
        """直接跑脚本：真仓库 0；把 test.yml 改坏的临时仓库 1。"""
        ok = subprocess.run([sys.executable, str(SCRIPT), str(REPO)], capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("✓", ok.stdout)
        with tempfile.TemporaryDirectory(prefix="qn-hosted-unit-tests-") as temp:
            step(self.test, HOSTED_JOB, HOSTED_STEP)["run"] = "swift test"
            root = write_repo(Path(temp), self.test, self.release)
            bad = subprocess.run([sys.executable, str(SCRIPT), str(root)], capture_output=True, text=True)
        self.assertEqual(bad.returncode, 1, bad.stdout + bad.stderr)
        self.assertIn("命令不一致", bad.stdout)


if __name__ == "__main__":
    unittest.main()

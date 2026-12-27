#!/usr/bin/env python3
"""tools/validate_workflow_structure.py 的自测：坏样本都是 2026-12-24 PR #261（CI 迁到托管 runner）真实踩到的，
或者这次迁移明确不许回退的接法。每个样本都要被抓住，真实仓库必须干净。"""
import sys
import tempfile
import unittest
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
import validate_workflow_structure as v  # noqa: E402

REPO = Path(__file__).resolve().parents[1]

GOOD = """\
name: Sample
on: [push]
jobs:
  build:
    runs-on: macos-15
    steps:
      - run: echo hi
"""


class WorkflowStructureTests(unittest.TestCase):
    def check(self, text, *files):
        """在临时仓库里放若干 workflow 文件，返回问题清单。`text` 写进 sample.yml。"""
        with tempfile.TemporaryDirectory(prefix="qn-wf-structure-") as temp:
            (Path(temp) / ".github" / "workflows").mkdir(parents=True)
            (Path(temp) / ".github" / "workflows" / "sample.yml").write_text(text, encoding="utf-8")
            for name, body in files:
                (Path(temp) / ".github" / "workflows" / name).write_text(body, encoding="utf-8")
            return v.problems(temp)

    def test_good_sample_has_no_problems(self):
        self.assertEqual(self.check(GOOD), [])

    def test_job_level_env_may_not_reference_runner_context(self):
        # 真实踩到的第一处：scratch 目录写在 job 级 env 里用了 runner.temp。
        # PyYAML 完全合法，GitHub 报 Unrecognized named-value: 'runner' 并判整个文件无效
        text = GOOD.replace("    runs-on: macos-15\n",
                            "    runs-on: macos-15\n    env:\n      SCRATCH: ${{ runner.temp }}/x\n")
        problems = self.check(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("job 级 env 的 SCRATCH 引用了 runner/steps 上下文", problems[0])

    def test_steps_and_env_contexts_are_also_rejected_in_job_env(self):
        for context in ("steps.fetch.outputs.source", "env.FOO", "job.status"):
            text = GOOD.replace("    runs-on: macos-15\n",
                                f"    runs-on: macos-15\n    env:\n      X: ${{{{ {context} }}}}\n")
            problems = self.check(text)
            self.assertEqual(len(problems), 1, (context, problems))

    def test_inputs_of_a_reused_workflow_must_live_under_with(self):
        # 真实踩到的第二处：通知 job 的 sha / ref 等输入顶到了 job 层（少缩进两格）。
        # YAML 里是合法的键，GitHub 报 Unexpected value 'sha'
        text = """\
name: Sample
on: [push]
jobs:
  notify:
    uses: owner/ci-tools/.github/workflows/notify.yml@main
    with:
      jobs: '{}'
    sha: ${{ github.sha }}
    ref: ${{ github.ref_name }}
"""
        problems = self.check(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("放在 job 层", problems[0])
        self.assertIn("['ref', 'sha']", problems[0])

    def test_correctly_indented_inputs_pass(self):
        text = """\
name: Sample
on: [push]
jobs:
  notify:
    uses: owner/ci-tools/.github/workflows/notify.yml@main
    with:
      jobs: '{}'
      sha: ${{ github.sha }}
    secrets:
      TOKEN: ${{ secrets.TOKEN }}
"""
        self.assertEqual(self.check(text), [])

    def test_self_hosted_runner_is_only_allowed_for_the_ui_smoke_job(self):
        text = GOOD.replace("runs-on: macos-15", "runs-on: [self-hosted, macos-heavy]")
        problems = self.check(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("还指向自托管 runner", problems[0])
        smoke = """\
name: UI Smoke
on: [push]
jobs:
  remote-ui-smoke:
    runs-on: [self-hosted, quitenote-ui]
    steps:
      - run: echo hi
"""
        self.assertEqual(self.check(GOOD, ("ui-smoke.yml", smoke)), [])

    def test_leftover_prewarm_is_reported(self):
        text = GOOD.replace("      - run: echo hi\n",
                            "      - run: |\n          source \"$GITHUB_WORKSPACE/tools/ci-prewarm-swiftpm.sh\"\n"
                            "          ci_swiftpm_prewarm\n")
        problems = self.check(text)
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("依赖预热", problems[0])

    def test_unparseable_file_is_reported_not_raised(self):
        problems = self.check("name: [broken\n  - a: b\n")
        self.assertEqual(len(problems), 1, problems)
        self.assertIn("解析不了", problems[0])

    def test_preflight_is_manual_and_cannot_start_or_publish_a_smoke_run(self):
        doc = yaml.safe_load((REPO / ".github/workflows/ui-smoke.yml").read_text(encoding="utf-8"))
        # PyYAML 1.1 将未加引号的 on 解析为 True。
        operation = doc.get("on", doc.get(True))["workflow_dispatch"]["inputs"]["operation"]
        self.assertEqual(operation["default"], "full")
        self.assertEqual(set(operation["options"]), {"full", "inspect", "minimize"})
        steps = doc["jobs"]["remote-ui-smoke"]["steps"]
        self.assertTrue(steps[0]["uses"].startswith("actions/checkout@"))
        self.assertIn("github.event_name == 'workflow_dispatch'", steps[1]["if"])
        self.assertIn("inspect_finder.py", steps[1]["run"])
        self.assertIn("check_host_idle.py", steps[2]["run"])
        for step in steps[2:]:
            with self.subTest(step=step.get("name", step.get("uses"))):
                self.assertIn("needs.build-dev-artifact.result == 'success'", step["if"])

    def test_real_repository_is_clean(self):
        self.assertEqual(v.problems(REPO), [])


if __name__ == "__main__":
    unittest.main()

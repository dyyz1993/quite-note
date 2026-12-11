#!/usr/bin/env python3
"""tools/validate_pr_closed_cancel.py 的自测：仓库里的真 workflow 必须过；把权限 / 触发 / 筛选 / 守卫改坏的样本必须红。

    python3 -m unittest discover -s tools -p 'test_validate_pr_closed_cancel.py' -v

为什么要这个护栏：pr-closed-cancel.yml 只在 PR 关掉时才跑，PR 上的「全绿」证明不了它是对的（issue #231）。
这里证明几件最要紧的事写坏了会被拦住：取消到了正在跑的 run、把 push 触发的 run 也算进来、同一个分支被两个
PR 用着时动了别人的、接口挂了 / 取消失败却还是绿的、把 ${{ }} 表达式直接写进了脚本正文。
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
SCRIPT = TOOLS / "validate_pr_closed_cancel.py"

spec = importlib.util.spec_from_file_location("validate_pr_closed_cancel", SCRIPT)
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def triggers(workflow):
    return workflow.get(True, workflow.get("on"))


class PrClosedCancelGuardTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.real = guard.load(REPO)

    def setUp(self):
        self.wf = copy.deepcopy(self.real)

    def step(self):
        return self.wf["jobs"][guard.JOB]["steps"][0]

    def replace_run(self, old, new):
        run = self.step()["run"]
        self.assertIn(old, run, f"run 段里找不到要改坏的那一句：{old}")
        self.step()["run"] = run.replace(old, new)

    def validate(self, workflow):
        """把改过的 workflow 写进临时仓库，跑验证器的 main()，返回（退出码, 输出）。"""
        with tempfile.TemporaryDirectory() as root:
            workflows = Path(root) / ".github" / "workflows"
            workflows.mkdir(parents=True)
            (workflows / guard.WORKFLOW).write_text(
                yaml.safe_dump(workflow, allow_unicode=True, sort_keys=False), encoding="utf-8")
            proc = subprocess.run([sys.executable, str(SCRIPT), root], capture_output=True, text=True, timeout=120)
            return proc.returncode, proc.stdout

    def assertRed(self, *fragments):
        rc, out = self.validate(self.wf)
        self.assertEqual(rc, 1, out)
        for fragment in fragments:
            self.assertIn(fragment, out)

    # ---- 仓库里的真 workflow ----

    def test_repo_workflow_passes(self):
        rc, out = self.validate(self.real)
        self.assertEqual(rc, 0, out)
        self.assertIn("6 幕演练都过", out)

    def test_validator_run_without_arguments_passes(self):
        proc = subprocess.run([sys.executable, str(SCRIPT)], capture_output=True, text=True, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)

    def test_static_check_is_clean_on_the_real_file(self):
        self.assertEqual(guard.static_problems(self.real), [])

    def test_real_run_block_never_executes_the_branch_name(self):
        files, env = guard.SCENES[0]["files"], guard.SCENES[0].get("env")
        result = guard.play(guard.render(guard.run_text_of(self.real)), files, env)
        self.assertFalse(result["pwned"])
        self.assertEqual(result["cancelled"], ["101", "102", "103"])

    def test_every_scene_names_its_files(self):
        """每一幕都得自带「开着的 PR 数」，不然假 gh 读不到文件、报的是别的错。"""
        for scene in guard.SCENES:
            with self.subTest(scene=scene["name"]):
                self.assertIn("open_pr_count", scene["files"])

    # ---- 坏样本：静态检查 ----

    def test_expression_written_into_run_block_is_rejected(self):
        self.step()["env"].pop("BRANCH")
        self.replace_run('"$BRANCH"', "${{ github.event.pull_request.head.ref }}")
        self.assertRed("run 段里不能直接写 ${{ }} 表达式")
        # 就算没有上面那句静态检查：表达式一进脚本正文就没了引号保护，这段分支名会被当成命令执行（留下一个文件）
        rendered = guard.render(self.step()["run"])
        self.assertTrue(guard.play(rendered, guard.SCENES[0]["files"])["pwned"])

    def test_undeclared_variable_is_rejected(self):
        self.replace_run('"$REPO"', '"$GITHUB_REPOSITORY"')
        self.assertRed("没在 env: 里声明的变量：['GITHUB_REPOSITORY']")

    def test_read_only_token_is_rejected(self):
        self.wf["permissions"]["actions"] = "read"
        self.assertRed("permissions 应该刚好是")

    def test_self_hosted_runner_is_rejected(self):
        self.wf["jobs"][guard.JOB]["runs-on"] = ["self-hosted", "macos-heavy"]
        self.assertRed("必须跑在托管的 ubuntu-latest 上")

    def test_extra_trigger_is_rejected(self):
        triggers(self.wf)["pull_request"]["types"] = ["closed", "opened"]
        self.assertRed("触发条件应该只有 pull_request 的 closed")
        triggers(self.wf)["workflow_dispatch"] = {}
        self.assertRed("触发条件应该只有 pull_request 的 closed")

    # ---- 坏样本：演练（假 gh 用真的 jq 执行筛选）----

    def test_cancelling_in_progress_runs_is_rejected(self):
        self.replace_run(' and .status != "in_progress"', "")
        self.assertRed("期望 ['pr list', 'GET', 'POST 101', 'POST 102', 'POST 103']",
                       "实际 ['pr list', 'GET', 'POST 101', 'POST 102', 'POST 103', 'POST 104']")

    def test_counting_push_runs_is_rejected(self):
        self.replace_run("-f event=pull_request ", "")
        self.assertRed("列 run 的请求少了筛选 ['event=pull_request']")

    def test_shared_branch_guard_removed_is_rejected(self):
        self.replace_run('if [ "$others" != "0" ]; then', 'if [ "$others" = "不会等于这个" ]; then')
        self.assertRed("head 分支还被别的开着的 PR 用着", "实际 ['pr list', 'GET', 'POST 101'")

    def test_fork_skip_removed_is_rejected(self):
        self.replace_run('if [ "$IS_FORK" = "true" ]; then', 'if [ "$IS_FORK" = "never" ]; then')
        self.assertRed("来自 fork 的 PR", "实际 ['pr list', 'GET'")

    def test_swallowing_a_failed_cancel_is_rejected(self):
        self.replace_run(
            '[ "$failed" -eq 0 ] || { echo "有 $failed 个 run 没取消掉"; exit 1; }', "true")
        self.assertRed("有一个取消不了", "退出码应该非零，实际 0")

    def test_swallowing_a_failed_list_is_rejected(self):
        self.replace_run('ids="$(gh api --paginate -X GET', 'ids="$( { gh api --paginate -X GET')
        self.replace_run('"\\(.id)\\t\\(.status)\\t\\(.name)"\')"', '"\\(.id)\\t\\(.status)\\t\\(.name)"\' || true; } )"')
        self.assertRed("列 run 的接口挂了", "退出码应该非零，实际 0")

    def test_rename_the_step_env_and_the_validator_notices(self):
        """env 里少一个（比如把 IS_FORK 拿掉、写死成 false）：fork 的 PR 会被白查一圈还取消不了。"""
        self.step()["env"].pop("IS_FORK")
        self.step()["run"] = self.step()["run"].replace('[ "$IS_FORK" = "true" ]', "false")
        self.assertRed("步骤的 env 应该刚好是这几个")


if __name__ == "__main__":
    unittest.main()

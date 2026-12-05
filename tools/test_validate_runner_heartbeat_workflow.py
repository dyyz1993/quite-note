#!/usr/bin/env python3
"""tools/validate_runner_heartbeat_workflow.py 的自测：真 workflow 要过；把条件一个个改坏，验证器必须报对应的错。

    python3 -m unittest discover -s tools -p 'test_validate_runner_heartbeat_workflow.py' -v

每个坏样本都是把 runner-heartbeat.yml 解析出来、在内存里改一处，再交给验证器；断言报错里有对应的关键字，
防止「因为别的原因报了错」蒙混过关。全程本地假服务，不联网、不推手机。
"""
import copy
import importlib.util
import unittest
from pathlib import Path

import yaml

REPO = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "validate_runner_heartbeat_workflow", Path(__file__).resolve().parent / "validate_runner_heartbeat_workflow.py")
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)


def load():
    return yaml.safe_load((REPO / ".github/workflows/runner-heartbeat.yml").read_text(encoding="utf-8"))


def step(doc, step_id):
    for item in doc["jobs"][v.JOB]["steps"]:
        if item.get("id") == step_id:
            return item
    raise AssertionError(f"workflow 里没有 id={step_id} 的步骤")


def uses(doc, action):
    for item in doc["jobs"][v.JOB]["steps"]:
        if item.get("uses") == action:
            return item
    raise AssertionError(f"workflow 里没有用到 {action} 的步骤")


class ValidatorTests(unittest.TestCase):
    def test_the_real_workflow_passes(self):
        self.assertEqual(v.validate(load()), [])

    def check_mutation(self, mutate, keyword, only=()):
        """only：这个坏样本在哪几幕里会被发现（空 = 静态检查就能发现）。只演需要的幕，省时间。"""
        doc = copy.deepcopy(load())
        mutate(doc)
        problems = v.validate(doc, only=list(only))
        self.assertTrue(problems, "改坏了却没报错")
        self.assertTrue(any(keyword in p for p in problems), f"没有报出预期的「{keyword}」：{problems}")

    def test_pushing_again_for_the_same_problem_on_the_same_day_is_caught(self):
        def mutate(doc):
            step(doc, "push")["if"] = "steps.check.outputs.ok == 'false' && (github.event_name == 'schedule' || inputs.push == true)"
        self.check_mutation(mutate, "同一天第二次", only=["first", "again"])

    def test_drill_samples_must_never_push(self):
        def mutate(doc):
            step(doc, "push")["if"] = "steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
        self.check_mutation(mutate, "演练样本 offline", only=["drill_offline"])

    def test_push_true_alone_must_not_push_in_a_drill(self):
        # 坏样本：只看「push 开关」、不看是不是真实模式 → 演练样本勾了 push 也会真推
        def mutate(doc):
            step(doc, "push")["if"] = ("steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
                                       " && inputs.push == true")
        self.check_mutation(mutate, "演练样本 offline", only=["drill_offline"])

    def test_check_step_must_not_fail_the_job_before_the_push(self):
        def mutate(doc):
            step(doc, "check").pop("continue-on-error")
        self.check_mutation(mutate, "失败的步骤是 check", only=["first"])

    def test_final_step_must_turn_the_run_red(self):
        def mutate(doc):
            step(doc, "final")["run"] = step(doc, "final")["run"].replace("exit 2", "exit 0")
        self.check_mutation(mutate, "定时·离线（第一次）", only=["first"])

    def test_final_step_must_stay_green_for_drills(self):
        def mutate(doc):
            step(doc, "final")["if"] = "steps.check.outputs.ok == 'false'"
        self.check_mutation(mutate, "演练样本 offline", only=["drill_offline"])

    def test_save_and_restore_keys_must_match(self):
        def mutate(doc):
            uses(doc, "actions/cache/save@v4")["with"]["key"] = "runner-heartbeat-${{ steps.check.outputs.signature }}"
        self.check_mutation(mutate, "key 不一样")

    def test_restore_must_only_look_up(self):
        def mutate(doc):
            uses(doc, "actions/cache/restore@v4")["with"].pop("lookup-only")
        self.check_mutation(mutate, "lookup-only")

    def test_no_other_triggers(self):
        self.check_mutation(lambda doc: doc[True].__setitem__("pull_request", {}), "触发方式")

    def test_no_write_permissions(self):
        self.check_mutation(lambda doc: doc["permissions"].__setitem__("actions", "write"), "权限")

    def test_never_on_self_hosted_runners(self):
        self.check_mutation(lambda doc: doc["jobs"][v.JOB].__setitem__("runs-on", ["self-hosted", "macos-heavy"]),
                            "自托管")

    def test_unknown_actions_are_rejected(self):
        self.check_mutation(lambda doc: uses(doc, "actions/checkout@v4").__setitem__("uses", "somebody/thing@v1"),
                            "白名单")


class ExpressionTests(unittest.TestCase):
    """求值器只认本 workflow 用到的子集；GitHub 的比较规则要像：空值按类型统一后再比、字符串不分大小写。"""

    def eval(self, text, **ctx):
        return v.evaluate(v.parse(v.tokenize(text)), ctx)

    def test_operators(self):
        ctx = {"a": {"b": "false"}, "n": 3, "flag": True}
        self.assertTrue(self.eval("a.b == 'false'", **ctx))
        self.assertTrue(self.eval("a.b == 'FALSE'", **ctx))            # GitHub 的 == 不分大小写
        self.assertFalse(self.eval("a.b != 'false'", **ctx))
        self.assertTrue(self.eval("always()", **ctx))
        self.assertFalse(self.eval("!flag", **ctx))
        self.assertTrue(self.eval("flag && n == 3", **ctx))
        self.assertFalse(self.eval("missing == 'x'", **ctx))
        self.assertTrue(self.eval("missing == ''", **ctx))
        self.assertFalse(self.eval("missing == true", **ctx))
        self.assertTrue(self.eval("flag == true", **ctx))
        self.assertFalse(self.eval("(a.b == 'x' || a.b == 'y') && flag", **ctx))

    def test_render(self):
        ctx = {"inputs": {"scenario": None, "push": True}, "steps": {"check": {"outputs": {"ok": "false"}}}}
        self.assertEqual(v.render("--scenario='${{ inputs.scenario }}'", ctx), "--scenario=''")
        self.assertEqual(v.render("${{ inputs.push }}/${{ steps.check.outputs.ok }}", ctx), "true/false")

    def test_syntax_errors_are_not_swallowed(self):
        for bad in ("a ==", "func(1)", "(a", "a b"):
            with self.assertRaises(ValueError, msg=bad):
                v.parse(v.tokenize(bad))


if __name__ == "__main__":
    unittest.main()

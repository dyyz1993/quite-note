#!/usr/bin/env python3
"""tools/validate_runner_heartbeat_workflow.py 的自测：真 workflow 要过；把条件一个个改坏，验证器必须报对应的错。

    python3 -m unittest discover -s tools -p 'test_validate_runner_heartbeat_workflow.py' -v

每个坏样本都是把 runner-heartbeat.yml 解析出来、在内存里改一处，再交给验证器（脚本侧的坏样本见
test_api_failure_must_surface_as_self_error）；断言报错里有对应的关键字，
防止「因为别的原因报了错」蒙混过关。全程本地假服务，不联网、不推手机。
"""
import copy
import importlib.util
import tempfile
import unittest
import unittest.mock as mock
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


def swap_steps(doc, first, second):
    steps = doc["jobs"][v.JOB]["steps"]
    i, j = [n for n, x in enumerate(steps) if x.get("id") in (first, second)]
    steps[i], steps[j] = steps[j], steps[i]


def named_step(doc, name):
    for item in doc["jobs"][v.JOB]["steps"]:
        if item.get("name") == name:
            return item
    raise AssertionError(f"workflow 里没有名字是「{name}」的步骤")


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
        self.check_mutation(mutate, "演练样本 not-taking", only=["drill_not_taking"])

    def test_push_true_alone_must_not_push_in_a_drill(self):
        # 坏样本：只看「push 开关」、不看是不是真实模式 → 演练样本勾了 push 也会真推
        def mutate(doc):
            step(doc, "push")["if"] = ("steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
                                       " && inputs.push == true")
        self.check_mutation(mutate, "演练样本 not-taking", only=["drill_not_taking"])

    def test_check_step_must_not_fail_the_job_before_the_push(self):
        def mutate(doc):
            step(doc, "check").pop("continue-on-error")
        self.check_mutation(mutate, "失败的步骤是 check", only=["first"])

    def test_final_step_must_turn_the_run_red(self):
        def mutate(doc):
            step(doc, "final")["run"] = step(doc, "final")["run"].replace("exit 2", "exit 0")
        self.check_mutation(mutate, "定时·接不了活（第一次）", only=["first"])

    def test_final_step_must_stay_green_for_drills(self):
        def mutate(doc):
            step(doc, "final")["if"] = "steps.check.outputs.ok == 'false'"
        self.check_mutation(mutate, "演练样本 not-taking", only=["drill_not_taking"])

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

    # ---- 2026-12-06 返工新加的钉子（第一版的模拟器把这些全盖住了）----

    def test_check_step_must_pass_the_token_in_env(self):
        # GITHUB_TOKEN 不是 run: 步骤的默认环境变量：忘了传，真实运行时脚本以用法错误退出、什么都不查
        def mutate(doc):
            step(doc, "check")["env"].pop("GITHUB_TOKEN")
        self.check_mutation(mutate, "GITHUB_TOKEN", only=["first"])

    def test_simulator_does_not_inject_a_token_behind_the_workflows_back(self):
        # 模拟器不许替 workflow 补令牌：默认环境里没有 GITHUB_TOKEN，假令牌只能经 check 步骤自己的 env 进去。
        # 坏样本：去掉 check 步骤的 env 以后，脚本必须像真实环境一样报「没有 GITHUB_TOKEN」
        self.assertNotIn("GITHUB_TOKEN", v.DEFAULT_ENV)
        doc = load()
        step(doc, "check")["env"].pop("GITHUB_TOKEN")
        with v.api_server("healthy") as api:
            result = v.simulate(doc, event="schedule", inputs={}, cache=set(), api=api,
                                push=v.FakeServer({"/key/": (200, {}, {})}))
        self.assertIn("没有 GITHUB_TOKEN", result["logs"]["check"])
        self.assertNotIn("check", result["cache_saved"])

    def test_marker_step_must_come_after_the_push_step(self):
        # 先记后推：推失败了标记已经写了，当天不会再提醒
        def mutate(doc):
            swap_steps(doc, "mark", "push")
        self.check_mutation(mutate, "排在推送")

    def test_manual_run_without_push_must_not_store_the_marker(self):
        # 没推就不算提醒过；记了会把当天真实告警的名额占掉
        def mutate(doc):
            step(doc, "mark")["if"] = "steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
        self.check_mutation(mutate, "手动 real + push=false：不该写标记", only=["real_nopush"])

    def test_failed_push_must_not_store_the_marker(self):
        def mutate(doc):
            step(doc, "mark")["if"] = ("steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
                                       " && (github.event_name == 'schedule' || inputs.push == true)")
        self.check_mutation(mutate, "定时·推送失败：不该存", only=["push_fail"])

    def test_push_step_failure_must_be_visible_to_the_marker_step(self):
        # 推送步骤不许把失败吞掉（exit 0）：标记步骤靠它的 outcome 决定写不写
        def mutate(doc):
            step(doc, "push")["run"] = step(doc, "push")["run"].replace('exit "$code"', "exit 0")
        self.check_mutation(mutate, "定时·推送失败：不该存", only=["push_fail"])

    def test_push_step_must_not_abort_the_job(self):
        # 推失败 job 就停的话，摘要和 final 都跑不到；但它必须 continue-on-error 而不是悄悄成功
        def mutate(doc):
            step(doc, "push").pop("continue-on-error")
        self.check_mutation(mutate, "失败的步骤是 push", only=["push_fail"])

    def test_saving_the_marker_must_follow_the_marker_step(self):
        def mutate(doc):
            uses(doc, "actions/cache/save@v4")["if"] = "steps.check.outputs.ok == 'false' && steps.dedup.outputs.cache-hit != 'true'"
        self.check_mutation(mutate, "steps.mark.outcome")

    def test_summary_must_say_which_push_branch_ran(self):
        def mutate(doc):
            named_step(doc, "摘要")["run"] = named_step(doc, "摘要")["run"].replace('echo "- 推送：${push_text}"', "")
        self.check_mutation(mutate, "推送：", only=["first"])

    def test_missing_push_url_must_count_as_not_pushed(self):
        # 没配地址却假装推成功了：标记被写下、当天真实告警的名额被占掉
        def mutate(doc):
            step(doc, "push")["run"] = step(doc, "push")["run"].replace("exit 3", "exit 0")
        self.check_mutation(mutate, "定时·没配 PHONE_PUSH_URL", only=["no_secret"])

    def test_api_failure_must_surface_as_self_error(self):
        # 坏样本在脚本里：查 API 失败后 exit 1 了事（第一版的行为）→ 没有 self-error、不推、标记也不写
        source = (REPO / "tools/validate_runner_health.py").read_text(encoding="utf-8")
        needle = "state = error_state(args.repo, runners, now, e)"
        self.assertIn(needle, source)
        with tempfile.TemporaryDirectory() as temp:
            broken = Path(temp) / "validate_runner_health.py"
            broken.write_text(source.replace(needle, "print(e); return 1"), encoding="utf-8")
            with mock.patch.object(v, "SCRIPT", str(broken)):
                problems = v.validate(load(), only=["api_error"])
        self.assertTrue(problems, "改坏了却没报错")
        self.assertTrue(any("定时·API 500" in p for p in problems), problems)

    # ---------- 默认环境变量的名字（2026-12-06：合并后第一次演练摘要步骤红了，本地却全绿） ----------
    def test_default_env_is_the_documented_list_not_what_i_remember(self):
        # 摘要文件叫 GITHUB_STEP_SUMMARY；GITHUB_SUMMARY 这个名字是我当时凭空写进模拟器的
        self.assertIn("GITHUB_STEP_SUMMARY", v.DEFAULT_ENV)
        self.assertNotIn("GITHUB_SUMMARY", v.DEFAULT_ENV)
        self.assertNotIn("GITHUB_TOKEN", v.DEFAULT_ENV)
        self.assertEqual(len(v.DEFAULT_ENV), len(set(v.DEFAULT_ENV)), "默认变量表里有重复")

    def test_summary_step_writes_to_the_real_summary_file(self):
        # 真实 workflow：摘要步骤引用的每个默认变量都真实存在
        doc = load()
        self.assertEqual(v.referenced_default_vars(named_step(doc, "摘要")), {"GITHUB_STEP_SUMMARY"})

        # 已知坏样本（PR #57 的原稿）：写成 GITHUB_SUMMARY。静态检查直接报出来……
        def mutate(bad):
            summary = named_step(bad, "摘要")
            summary["run"] = summary["run"].replace("GITHUB_STEP_SUMMARY", "GITHUB_SUMMARY")
        self.check_mutation(mutate, "$GITHUB_SUMMARY")
        # ……模拟器也不再凭空给这个变量：healthy 这一幕的摘要步骤会像真实环境一样失败
        self.check_mutation(mutate, "实际失败的步骤是 summary", only=["healthy"])

    def test_all_scenes_are_covered(self):
        self.assertEqual(len(v.SCENES), 10)
        self.assertIn("api_error", v.SCENES)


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

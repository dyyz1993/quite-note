#!/usr/bin/env python3
"""护栏：test.yml 的「Unit tests (GitHub-hosted macos-15)」必须和 release.yml 的「运行全部单元测试」
用同一个托管镜像、逐字相同的命令。

    python3 tools/validate_hosted_unit_tests.py [仓库目录]      # 不一致就 exit 1

为什么要卡：发版的单测跑在 GitHub 托管 macos-15 上，日常的单测只在开发机上跑，两边系统字体的度量不一样——
测试里写死的度量在 PR 上全绿、打完 tag 才红（2026-12-10 v1.13.0 第一次发版，issue #185）。所以 test.yml
里加了一个同镜像的 job 在 PR 上先跑一遍。两条命令分别写在两个 workflow 里，改了一处忘另一处就等于没加，
这里逐字比；换镜像时 release.yml、test.yml 的 release-flavor 和 unit-tests-hosted 三处一起改。
自测（含已知坏样本）：tools/test_validate_hosted_unit_tests.py。
"""
import sys
from pathlib import Path

import yaml

HOSTED_JOB = "unit-tests-hosted"
RELEASE_STEP = "运行全部单元测试"
HOSTED_STEP = "运行全部单元测试（与 release.yml 同一条命令）"


def _labels(runs_on):
    """runs-on 可能是字符串（可以是逗号分隔的标签串）或列表，统一成标签列表。"""
    if runs_on is None:
        return []
    if isinstance(runs_on, str):
        return [label.strip() for label in runs_on.split(",") if label.strip()]
    return [str(label).strip() for label in runs_on]


def _squash(text):
    return " ".join((text or "").split())


def _step(workflow, job_id, step_name):
    for step in workflow["jobs"][job_id]["steps"]:
        if step.get("name") == step_name:
            return step
    raise KeyError(f"{job_id} 里没有名为「{step_name}」的步骤")


def check(test_workflow, release_workflow):
    """返回问题清单，空列表 = 通过。"""
    try:
        release_runs_on = _labels(release_workflow["jobs"]["release"]["runs-on"])
        hosted = test_workflow["jobs"][HOSTED_JOB]
        flavor_runs_on = _labels(test_workflow["jobs"]["release-flavor"]["runs-on"])
        release_command = _squash(_step(release_workflow, "release", RELEASE_STEP)["run"])
        hosted_command = _squash(_step(test_workflow, HOSTED_JOB, HOSTED_STEP)["run"])
        notify = test_workflow["jobs"]["feishu-notify"]
    except (KeyError, TypeError) as exc:
        return [f"读不到要核对的东西：{exc!r}（job 或步骤改名了？先改这里）"]
    hosted_runs_on = _labels(hosted.get("runs-on"))
    problems = []
    if hosted_runs_on != release_runs_on:
        problems.append(f"镜像不一致：release 是 {release_runs_on}，{HOSTED_JOB} 是 {hosted_runs_on}")
    if hosted_runs_on != flavor_runs_on:
        problems.append(f"镜像不一致：release-flavor 是 {flavor_runs_on}，{HOSTED_JOB} 是 {hosted_runs_on}")
    if hosted_command != release_command:
        problems.append(f"命令不一致：\n    release.yml：{release_command}\n    test.yml：{hosted_command}")
    if HOSTED_JOB not in [str(need) for need in (notify.get("needs") or [])]:
        problems.append(f"feishu-notify 的 needs 里没有 {HOSTED_JOB}（通知里看不到它的结果）")
    if f'"{HOSTED_JOB}":' not in str(notify.get("with", {}).get("jobs", "")):
        problems.append(f"feishu-notify 的 jobs 里没有 {HOSTED_JOB}（通知里看不到它的结果）")
    return problems


def load(repo):
    workflows = Path(repo) / ".github" / "workflows"
    with open(workflows / "test.yml", encoding="utf-8") as handle:
        test_workflow = yaml.safe_load(handle)
    with open(workflows / "release.yml", encoding="utf-8") as handle:
        release_workflow = yaml.safe_load(handle)
    return test_workflow, release_workflow


def main(argv):
    repo = Path(argv[1]).resolve() if len(argv) > 1 else Path(__file__).resolve().parents[1]
    problems = check(*load(repo))
    if not problems:
        print(f"✓ 发版同镜像的单测：{HOSTED_JOB} 和 release.yml 的「{RELEASE_STEP}」镜像相同、命令逐字相同，通知里带上了它")
        return 0
    print("✗ 发版同镜像的单测走样了（改一边忘另一边 = 这个 job 白加）：")
    for problem in problems:
        print(f"  {problem}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

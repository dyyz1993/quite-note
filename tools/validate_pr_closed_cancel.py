#!/usr/bin/env python3
"""护栏：pr-closed-cancel.yml（PR 合并 / 关掉后取消它还没开跑的 run）——解析、静态检查，再把 run 段原样在本地演一遍。

    python3 tools/validate_pr_closed_cancel.py [仓库目录]      # 有问题就 exit 1

为什么要卡：PR 关掉以后它排着没跑的 run 没人取消，构建机 runner 离线一阵再回来，先把已经合并的 PR 全跑一遍
（2026-12-11 排了 38 条，main 上要跑的 3 条排在最后，issue #231）。这个 workflow 只在 PR 关掉时才跑，
PR 上的「全绿」对它什么都没证明——所以在这里拿假的 gh 把它该响的情况演出来。
自测（含已知坏样本）：tools/test_validate_pr_closed_cancel.py。

假的 gh 列 run 时把 --jq 后面的筛选原样交给系统的 jq 执行（用的就是 gh api 收到的那份 JSON），所以筛选写错
（比如把「正在跑的不取消」那句拿掉）在这一步就会红；机器上没有 jq 时直接报错，不假装通过。
本地演练给 run 段的环境只有两样（账本 ERR-20261206-005：验证器「顺手」多给一个变量，真实环境就是坏的）：
  ① 步骤自己 env: 里声明的，值是假的；
  ② 托管 runner 上默认就有的 PATH 和 HOME。出处：默认环境变量清单
     https://docs.github.com/en/actions/reference/workflows-and-actions/variables#default-environment-variables
"""
import json
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

WORKFLOW = "pr-closed-cancel.yml"
JOB = "cancel"
EXPECTED_PERMISSIONS = {"actions": "write", "pull-requests": "read"}
EXPECTED_ENV = {
    "GH_TOKEN": "${{ github.token }}",
    "REPO": "${{ github.repository }}",
    "BRANCH": "${{ github.event.pull_request.head.ref }}",
    "PR_NUMBER": "${{ github.event.pull_request.number }}",
    "IS_FORK": "${{ github.event.pull_request.head.repo.fork }}",
}
# 托管 runner 上默认就有、这个 run 段可以用的环境变量只有这两个（出处见文件头）。
RUNNER_DEFAULTS = ("PATH", "HOME")
# 声明了、但脚本正文不引用的变量：gh 自己从环境里读它。
READ_BY_GH = {"GH_TOKEN"}
# 演练时给 env: 里的变量填的假值。分支名故意带一段能执行的字符：它只能作为一个参数传给 gh，
# 不能被拼进脚本正文（表达式写进 run: 段就是这样被拼进去的）。
PWNED = "PWNED-12345"
FAKE_EVENT = {
    "GH_TOKEN": "stub-token",
    "REPO": "acme/app",
    "BRANCH": "feature/x;touch${IFS}" + PWNED,
    "PR_NUMBER": "42",
    "IS_FORK": "false",
}

# 假的 gh：每次调用记进 calls.log，按「幕」目录里的文件作答；不认识的调用退出 99。
# __JQ__ 在生成时换成这台机器上 jq 的绝对路径（run 段的环境里 PATH 只有两三个系统目录）。
STUB = r"""#!/bin/bash
set -u
dir='__SCENE_DIR__'
printf '%s\n' "$*" >> "$dir/calls.log"
sub="${1:-}"
method=''
endpoint=''
filter=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) shift; method="${1:-}";;
    --jq) shift; filter="${1:-}";;
    *actions/runs*) endpoint="$1";;
  esac
  shift
done
case "$sub" in
  pr) cat "$dir/open_pr_count"; exit 0;;
  api) ;;
  *) echo "假的 gh 不认识：$*" >&2; exit 99;;
esac
if [ "$method" = GET ]; then
  if [ -f "$dir/list_exit" ]; then exit "$(cat "$dir/list_exit")"; fi
  if [ -f "$dir/runs.json" ]; then '__JQ__' -r "$filter" "$dir/runs.json"; fi
  exit 0
fi
if [ "$method" = POST ]; then
  id="$(printf '%s' "$endpoint" | sed -E 's#.*/runs/([0-9]+)/cancel$#\1#')"
  if [ -f "$dir/cancel_fail_ids" ] && grep -qx "$id" "$dir/cancel_fail_ids"; then
    echo "HTTP 403: Resource not accessible by integration" >&2
    exit 1
  fi
  printf '%s\n' "$id" >> "$dir/cancelled.ids"
  exit 0
fi
echo "假的 gh 不认识这次调用：$*" >&2
exit 99
"""

# 假 API 的一页：三个没开跑的（排队 / 等托管机器 / 等审批）、一个在跑、一个已结束
RUNS_MIXED = {"total_count": 5, "workflow_runs": [
    {"id": 101, "status": "queued", "name": "Build macOS App"},
    {"id": 102, "status": "pending", "name": "Tests"},
    {"id": 103, "status": "waiting", "name": "UI Smoke"},
    {"id": 104, "status": "in_progress", "name": "Tests"},
    {"id": 105, "status": "completed", "name": "Tests"},
]}
RUNS_NONE = {"total_count": 0, "workflow_runs": []}


def _on(workflow):
    """PyYAML 按 YAML 1.1 把 on: 读成布尔键 True。"""
    return workflow.get(True, workflow.get("on"))


def static_problems(workflow):
    """返回问题清单，空列表 = 通过。"""
    problems = []
    if _on(workflow) != {"pull_request": {"types": ["closed"]}}:
        problems.append(f"触发条件应该只有 pull_request 的 closed：现在是 {_on(workflow)!r}")
    if workflow.get("permissions") != EXPECTED_PERMISSIONS:
        problems.append(f"permissions 应该刚好是 {EXPECTED_PERMISSIONS}：现在是 {workflow.get('permissions')!r}")
    jobs = workflow.get("jobs") or {}
    if list(jobs) != [JOB]:
        problems.append(f"应该只有一个 job（{JOB}）：现在是 {list(jobs)!r}")
    job = jobs.get(JOB) or {}
    if job.get("runs-on") != "ubuntu-latest":
        problems.append(f"必须跑在托管的 ubuntu-latest 上（不占自托管 runner）：现在是 {job.get('runs-on')!r}")
    steps = job.get("steps") or []
    if len(steps) != 1 or "run" not in steps[0] or "uses" in steps[0]:
        problems.append("应该只有一个 run 步骤，不引用外部 action")
        return problems
    run = steps[0]["run"]
    if "${{" in run:
        problems.append("run 段里不能直接写 ${{ }} 表达式（分支名会被当成命令执行），要用 env: 传进去")
    declared = steps[0].get("env") or {}
    if declared != EXPECTED_ENV:
        problems.append(f"步骤的 env 应该刚好是这几个：{EXPECTED_ENV}；现在是 {declared!r}")
    # 脚本里自己赋值的变量不算外部名字：name=… 和 read 后面列出来的那几个
    assigned = set(re.findall(r"(?m)(?<![$\w])([A-Za-z_]\w*)=", run))
    for match in re.finditer(r"\bread\s+(?:-\w+\s+)*((?:[A-Za-z_]\w*\s*)+)", run):
        assigned.update(match.group(1).split())
    used = set(re.findall(r"\$\{?([A-Za-z_]\w*)", run))
    unknown = sorted(used - set(declared) - set(RUNNER_DEFAULTS) - assigned)
    if unknown:
        problems.append(f"run 段用到、却没在 env: 里声明的变量：{unknown}（runner 的默认环境里没有它）")
    unused = sorted(set(declared) - used - READ_BY_GH)
    if unused:
        problems.append(f"env: 里声明了、run 段没用到：{unused}")
    return problems


def step_of(workflow):
    return workflow["jobs"][JOB]["steps"][0]


def run_text_of(workflow):
    return step_of(workflow)["run"]


def play(run_text, files=None, env_overrides=None):
    """把 run 段原样跑一遍（GitHub 的默认 shell 调法：bash --noprofile --norc -eo pipefail）。

    环境只有 RUNNER_DEFAULTS 和步骤 env: 的假值。返回 dict：rc / kinds（调用清单）/ out / pwned。
    """
    tmp = Path(tempfile.mkdtemp(prefix="pr-closed-cancel-"))
    try:
        work, scene, stub_bin = tmp / "work", tmp / "scene", tmp / "bin"
        for folder in (work, scene, stub_bin):
            folder.mkdir()
        for name, content in (files or {}).items():
            (scene / name).write_text(content, encoding="utf-8")
        jq = shutil.which("jq")
        if not jq:
            raise RuntimeError("这台机器上没有 jq：假 gh 要用它原样执行 --jq 后面的筛选")
        stub = stub_bin / "gh"
        stub.write_text(
            STUB.replace("__SCENE_DIR__", str(scene)).replace("__JQ__", jq), encoding="utf-8")
        stub.chmod(0o755)
        env = {"PATH": f"{stub_bin}:/usr/bin:/bin", "HOME": str(work), **FAKE_EVENT, **(env_overrides or {})}
        proc = subprocess.run(
            ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", run_text],
            cwd=work, env=env, capture_output=True, text=True, timeout=60,
        )
        calls_log = scene / "calls.log"
        calls = calls_log.read_text(encoding="utf-8").splitlines() if calls_log.exists() else []
        cancelled_log = scene / "cancelled.ids"
        cancelled = cancelled_log.read_text(encoding="utf-8").split() if cancelled_log.exists() else []
        pwned = any((folder / PWNED).exists() for folder in (work, stub_bin)) or PWNED in proc.stdout.split()
        return {
            "rc": proc.returncode,
            "calls": calls,
            "kinds": _kinds(calls),
            "cancelled": cancelled,
            "out": proc.stdout,
            "err": proc.stderr,
            "pwned": pwned,
        }
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def _kinds(calls):
    kinds = []
    for call in calls:
        if call.startswith("pr list"):
            kinds.append("pr list")
        elif call.startswith("api "):
            method = re.search(r"-X (GET|POST) ", call)
            if method and method.group(1) == "GET":
                kinds.append("GET")
                continue
            run_id = re.search(r"runs/(\d+)/cancel", call)
            kinds.append(f"POST {run_id.group(1)}" if run_id else "POST ?")
        else:
            kinds.append("??")
    return kinds


SCENES = [
    {
        "name": "三个没开跑的、一个在跑、两个已结束：只取消前三个",
        "files": {"open_pr_count": "0\n", "runs.json": json.dumps(RUNS_MIXED)},
        "kinds": ["pr list", "GET", "POST 101", "POST 102", "POST 103"],
        "rc": 0, "get_filters": True,
        "out": ["已取消 run 101", "已取消 run 103", "取消了 3 个 run"],
    },
    {
        "name": "没有还没开跑的 run",
        "files": {"open_pr_count": "0\n", "runs.json": json.dumps(RUNS_NONE)},
        "kinds": ["pr list", "GET"],
        "rc": 0, "get_filters": True,
        "out": ["没有还没开跑的 run"],
    },
    {
        "name": "head 分支还被别的开着的 PR 用着：一个都不动",
        "files": {"open_pr_count": "2\n", "runs.json": json.dumps(RUNS_MIXED)},
        "kinds": ["pr list"],
        "rc": 0,
        "out": ["还被 2 个开着的 PR 用着"],
    },
    {
        "name": "来自 fork 的 PR：令牌只读，不查也不取消",
        "files": {"open_pr_count": "0\n", "runs.json": json.dumps(RUNS_MIXED)},
        "env": {"IS_FORK": "true"},
        "kinds": [],
        "rc": 0,
        "out": ["来自 fork"],
    },
    {
        "name": "有一个取消不了：照常试完剩下的，最后以非零退出",
        "files": {"open_pr_count": "0\n", "runs.json": json.dumps(RUNS_MIXED), "cancel_fail_ids": "102\n"},
        "kinds": ["pr list", "GET", "POST 101", "POST 102", "POST 103"],
        "rc": "非零",
        "out": ["取消失败", "有 1 个 run 没取消掉"],
    },
    {
        "name": "列 run 的接口挂了：以非零退出，不去取消任何东西",
        "files": {"open_pr_count": "0\n", "list_exit": "1\n"},
        "kinds": ["pr list", "GET"],
        "rc": "非零",
    },
]


def scene_problems(run_text):
    problems = []
    for scene in SCENES:
        result = play(run_text, scene["files"], scene.get("env"))
        label = "「" + scene["name"] + "」"
        if result["pwned"]:
            problems.append(f"{label}：分支名被当成命令执行了（表达式写进了 run 段？）")
        if result["kinds"] != scene["kinds"]:
            problems.append(f"{label}：调用顺序不对，期望 {scene['kinds']}，实际 {result['kinds']}（错误输出：{result['err'].strip()[:300]}）")
        nonzero = result["rc"] != 0
        if (scene["rc"] == "非零") != nonzero:
            problems.append(f"{label}：退出码应该{'非零' if scene['rc'] == '非零' else '是 0'}，实际 {result['rc']}")
        missing = [text for text in scene.get("out", []) if text not in result["out"]]
        if missing:
            problems.append(f"{label}：输出里少了 {missing}（实际输出：{result['out'].strip()[:300]}）")
        if scene.get("get_filters"):
            get_calls = [call for call in result["calls"] if "-X GET " in call]
            filters = ["event=pull_request", f"branch={FAKE_EVENT['BRANCH']}", "per_page=100"]
            lost = [f for f in filters if not any(f in call for call in get_calls)]
            if lost:
                problems.append(f"{label}：列 run 的请求少了筛选 {lost}（会把别的分支、或者 push 触发的 run 也算进来）")
    return problems


def render(run_text):
    """模拟 GitHub 渲染：把 run 段里的 ${{ }} 换成假值（真 workflow 里不该有，见 static_problems）。"""
    for name, expression in EXPECTED_ENV.items():
        run_text = run_text.replace(expression, FAKE_EVENT[name])
    return run_text


def load(repo):
    path = Path(repo) / ".github" / "workflows" / WORKFLOW
    with open(path, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def main(argv):
    repo = Path(argv[1]).resolve() if len(argv) > 1 else Path(__file__).resolve().parents[1]
    workflow = load(repo)
    problems = static_problems(workflow)
    try:
        problems += scene_problems(run_text_of(workflow))
    except (KeyError, IndexError, TypeError) as exc:
        problems.append(f"读不到 run 段，演不了：{exc!r}（job / 步骤改名了？先改这里）")
    if not problems:
        print(f"✓ PR 关掉后取消它没开跑的 run：{WORKFLOW} 解析、静态检查、{len(SCENES)} 幕演练都过")
        return 0
    print(f"✗ {WORKFLOW} 走样了：")
    for problem in problems:
        print(f"  {problem}")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

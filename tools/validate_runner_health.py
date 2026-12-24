#!/usr/bin/env python3
"""自托管 runner 心跳：定时问一次「这几台 runner 现在能不能接活」，不能就推手机。

为什么要有它：runner 目录里的 proxy-watch.sh 管代理不通、监听进程不在、监听进程被系统挂起；
但它自己坏了 / 机器关了 / 网全断了的时候没有任何东西会说——2026-11-30 → 12-03 冒烟闸门静默停摆
3 天就是这样（账本 ERR-20261203-001、ERR-20261205-001）。这个脚本跑在 GitHub 托管的 runner 上，
只读 Actions API，不碰任何一台自建机器；入口是 .github/workflows/runner-heartbeat.yml（每小时）。

数据来源只有 runs 和 jobs 两组接口（都只要 actions: read）。不查 runner 列表：
GITHUB_TOKEN 调 GET /repos/{o}/{r}/actions/runners 是 403「Resource not accessible by integration」，
那个接口要 Administration 读权限，workflow 的 permissions: 里没有这一项（run 47545787642 实测）。
runner 的配置因此是「名字 = 它独有的标签」（--runner 名字=标签），一个 job 属于哪台 runner 看它的 labels。

局限（看门狗自己哑了的情况）：
  runner 空闲时离线、并且没有任何 job 排队，这个心跳看不出来——没有 job 就没有痕迹。
  下一个 job 排队超过 --stale-minutes（默认 20）会被抓到。要直接的 runner 状态（在线 / 离线）
  得用带 Administration 读权限的令牌，GITHUB_TOKEN 不行（run 47545787642 实测 403）。

判定（每一条的坏样本在 tools/test_validate_runner_health.py）：
  not-taking   一个自托管 job 排队超过 --stale-minutes，它所属的 runner 上没有在跑的 job、
               它所在的 run 里也没有在跑的 job，却没人接（每个 run 只报最老的那个）
  hung         一个自托管 job 在跑，started_at 距今超过 --hang-minutes 还没完
  infra-fail   同一台 runner 最近 --consecutive 个已跑完的自托管 job（按 completed_at 倒序）
               都「没跑到任何业务步骤就失败」（只有 Set up job / Complete job 的失败 = 网络 / 环境问题；
               跑过业务步骤的红是代码红，不算）
  self-error   查 Actions API 失败——心跳自己没跑成。也当问题报、也推手机、也走去重
不算问题的：
  - job 排队但它所属的 runner 正在忙（正常排队）
  - job 所在的 run 里还有 job 在跑（等上游依赖的 job 在 API 里也是 queued、计时从 run 创建算起，
    和「没人接」分不开——2026-12-05 实测 Tests 流水线里的「App Store flavor」就是这样）
  - GitHub 托管 runner 上的排队
  - labels 带 self-hosted 但不属于任何已配置 runner 的 job：忽略，只在报告里数一行

    python3 tools/validate_runner_health.py                      # 查真实 API；有问题退出码 2
    python3 tools/validate_runner_health.py --scenario not-taking  # 用内置样本走失败路径，不查 API、不推
    python3 tools/validate_runner_health.py --state-out s.json   # 把查到的原始状态落盘，后面推送用
    python3 tools/validate_runner_health.py --notify --state-in s.json [--push-url URL]
                                                               # 按落盘的状态重新判定并推送；不给 --push-url 只打印

退出码：0 = 没问题（或推送成功 / 只打印）；2 = 有问题（含 self-error）；1 = 用法错误；3 = 推送失败（--notify）。
推送格式和 release.yml 的「Phone Push Notification」是同一套（GET <PHONE_PUSH_URL>/<标题>/<正文>?icon&url&group），
那边是一段内联 Python，改推送格式时两处一起改。推送失败退出码 3：workflow 用它决定要不要记「今天提醒过了」——
推失败不记，下一轮才会重试。同一个问题集合同一个 UTC 日只推一次（workflow 里按 signature 用 cache key 去重）。

自测：tools/test_validate_runner_health.py
"""
import argparse
import datetime as dt
import hashlib
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

API_ROOT = "https://api.github.com"
# 只剩测试机上的冒烟 runner：开发机上的 macos-heavy-main 已于 2026-12-24 删除（CI 改到 GitHub 托管 runner）
DEFAULT_RUNNERS = "quitenote-ui-xyz=quitenote-ui"
# runner 进程自己加的步骤；一个失败的 job 只有这些 = 没跑到任何业务步骤
SYSTEM_STEPS = {"Set up job", "Complete job"}
JOB_FIELDS = ("id", "run_id", "workflow_name", "name", "status", "conclusion", "created_at", "started_at",
              "completed_at", "runner_name", "labels")
ICON_URL = ("https://image-clip.docker.19930810.xyz:8443/api/image"
            "?id=9fbb8374-8ef8-4557-9e2d-f42d469dcd9c&cx=-2&cy=-3&cw=127&ch=127")
PUSH_GROUP = "QuiteNote CI"
PUSH_TITLE = "Quite Note CI runner 接不了活"
TIME_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
PUSH_BODY_LIMIT = 300


class APIError(RuntimeError):
    pass


class Parser(argparse.ArgumentParser):
    """用法错误退出码 1（argparse 默认是 2，和「有问题」撞了）。"""

    def error(self, message):
        self.print_usage(sys.stderr)
        self.exit(1, f"{self.prog}: error: {message}\n")


@dataclass
class Problem:
    code: str
    subject: str
    text: str


@dataclass
class Report:
    problems: list

    @property
    def ok(self):
        return not self.problems

    @property
    def signature(self):
        """问题集合的指纹：同一个指纹 = 同一个问题还没好。和顺序无关，提示文字变了也不变。"""
        keys = sorted(f"{p.code}:{p.subject}" for p in self.problems)
        return hashlib.sha1("|".join(keys).encode()).hexdigest()[:12]


# ---------------------------------------------------------------------------
# 判定（纯函数）
# ---------------------------------------------------------------------------

def parse_time(text):
    return dt.datetime.strptime(text, TIME_FORMAT).replace(tzinfo=dt.timezone.utc)


def minutes_between(later, earlier):
    return (later - earlier).total_seconds() / 60.0


def parse_runners(pairs):
    """「名字=标签」的列表 → [{"name", "label"}]。标签不区分大小写地存着。"""
    runners = []
    for pair in pairs:
        name, separator, label = pair.strip().partition("=")
        if not separator or not name or not label:
            raise ValueError(f"runner 配置要写成 名字=标签，现在是「{pair}」")
        runners.append({"name": name, "label": label.lower()})
    return runners


def owner_of(job, runners):
    """job 属于哪台 runner：它的 labels 里有那台独有的标签。不属于任何一台返回 None。"""
    labels = {x.lower() for x in job.get("labels") or []}
    for runner in runners:
        if runner["label"] in labels:
            return runner["name"]
    return None


def is_self_hosted(job):
    return "self-hosted" in {x.lower() for x in job.get("labels") or []}


def count_unassigned(state):
    """带 self-hosted 标签、但不属于任何已配置 runner 的 job 数（不是问题，只是报告里数一行）。"""
    return sum(1 for job in state["jobs"] if is_self_hosted(job) and owner_of(job, state["runners"]) is None)


def is_infra_failure(job):
    """没跑到任何业务步骤的失败才是基础设施故障；取消、跑过业务步骤的红都不算。"""
    if job.get("conclusion") != "failure":
        return False
    return not [step for step in job.get("steps") or [] if step["name"] not in SYSTEM_STEPS]


def stuck_queued_jobs(state, stale_minutes):
    """排队太久、又不能归因于「在忙 / 等上游」的自托管 job，每个 run 只取最早的一个。

    等 job 的 run 里只要还有 job 在跑就整个跳过：等上游依赖的 job 和「没人接」在 API 里长得一样。
    """
    now = parse_time(state["now"])
    busy_runners = {owner_of(job, state["runners"]) for job in state["jobs"] if job["status"] == "in_progress"}
    running_runs = {job["run_id"] for job in state["jobs"] if job["status"] == "in_progress"}
    oldest = {}
    for job in state["jobs"]:
        if job["status"] != "queued" or not is_self_hosted(job):
            continue
        owner = owner_of(job, state["runners"])
        if owner is None or owner in busy_runners or job["run_id"] in running_runs:
            continue
        if minutes_between(now, parse_time(job["created_at"])) < stale_minutes:
            continue
        if job["run_id"] not in oldest or job["created_at"] < oldest[job["run_id"]]["created_at"]:
            oldest[job["run_id"]] = job
    return list(oldest.values())


def assess(state, stale_minutes=20.0, hang_minutes=90.0, consecutive=3):
    now = parse_time(state["now"])
    runners = list(state["runners"])
    names = [r["name"] for r in runners]
    jobs = list(state["jobs"])
    problems = []

    # 0. 心跳自己没跑成：也当问题报，走同一套输出 / 去重 / 推送
    if state.get("error"):
        problems.append(Problem("self-error", "heartbeat", f"心跳自己没跑成：{state['error']}"))
        return Report(problems)

    # 1. 排队太久、所属的 runner 却闲着 = 没人接活
    for job in stuck_queued_jobs(state, stale_minutes):
        age = minutes_between(now, parse_time(job["created_at"]))
        owner = owner_of(job, runners)
        problems.append(Problem(
            "not-taking", job["name"],
            f"「{job['name']}」排队 {age:.0f} 分钟，{owner} 上没有在跑的 job，却没有接"))

    # 2. 跑太久的 job
    for job in jobs:
        if job["status"] != "in_progress":
            continue
        owner = owner_of(job, runners)
        if owner is None:
            continue
        age = minutes_between(now, parse_time(job.get("started_at") or job["created_at"]))
        if age >= hang_minutes:
            problems.append(Problem(
                "hung", owner, f"「{job['name']}」在 {owner} 上已经跑了 {age:.0f} 分钟还没完"))

    # 3. 同一台 runner 接连「没跑到业务步骤就失败」
    done = [j for j in jobs if j["status"] == "completed"]
    for name in names:
        history = sorted((j for j in done if owner_of(j, runners) == name),
                         key=lambda j: j.get("completed_at") or j["created_at"], reverse=True)
        latest = history[:consecutive]
        if len(latest) == consecutive and all(is_infra_failure(j) for j in latest):
            problems.append(Problem(
                "infra-fail", name,
                f"{name} 最近 {consecutive} 个 job 都没跑到业务步骤就失败（网络 / 环境问题，不是代码红）"))

    return Report(problems)


# ---------------------------------------------------------------------------
# 取数（Actions API，只读）
# ---------------------------------------------------------------------------

def next_link(link_header):
    """Link: <url>; rel="next", <url2>; rel="last" → 取 rel=next 的 url，没有返回 None。"""
    for part in link_header.split(","):
        pieces = [p.strip() for p in part.split(";")]
        if len(pieces) >= 2 and pieces[0].startswith("<") and pieces[0].endswith(">") \
                and any(p.startswith('rel="next"') for p in pieces[1:]):
            return pieces[0][1:-1]
    return None


def api_get_json(token, path, params=None, api_root=API_ROOT, urlopen=urllib.request.urlopen, max_pages=20):
    """GET 并跟着 Link 头翻页，最多取 max_pages 页（到头了就停，不报错——「只看最近 15 个跑完的」是正常的截断）；
    列表接口返回合并后的数组，单个对象原样返回。失败抛 APIError。"""
    headers = {"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
               "User-Agent": "QuiteNote-CI", "X-GitHub-Api-Version": "2022-11-28"}
    items, url, pages = [], f"{api_root}{path}", 0
    if params:
        url += "?" + urllib.parse.urlencode(params)
    while url:
        pages += 1
        try:
            with urlopen(urllib.request.Request(url, headers=headers), timeout=30) as resp:
                body = json.loads(resp.read().decode("utf-8"))
                link = resp.headers.get("Link") or ""
        except urllib.error.HTTPError as e:
            raise APIError(f"GET {url} → HTTP {e.code}") from e
        except (urllib.error.URLError, OSError, ValueError) as e:
            raise APIError(f"GET {url} 失败：{e}") from e
        if isinstance(body, list):
            items.extend(body)
        elif isinstance(body, dict):
            lists = [v for v in body.values() if isinstance(v, list)]
            if len(lists) != 1:
                if link:
                    raise APIError(f"{url}: 多页响应不是列表接口")
                return body
            items.extend(lists[0])
        else:
            raise APIError(f"{url}: 响应不是 JSON 对象")
        url = next_link(link) if pages < max_pages else None
    return items


def fetch_state(token, repo, runners, now=None, api_root=API_ROOT, urlopen=urllib.request.urlopen):
    """查活跃的 run（在跑 / 排队）、最近跑完的 run，以及它们的 job，整理成 assess() 要的形状。"""
    now = now or dt.datetime.now(dt.timezone.utc)

    def get(path, params=None, max_pages=20):
        return api_get_json(token, path, params, api_root=api_root, urlopen=urlopen, max_pages=max_pages)

    runs_path = f"/repos/{repo}/actions/runs"
    jobs, seen_runs = [], set()
    # 在跑 / 排队的各最多 3 页（每页 100）；最近跑完的只看 15 个
    for status, per_page, max_pages in (("in_progress", 100, 3), ("queued", 100, 3), ("completed", 15, 1)):
        for run in get(runs_path, {"status": status, "per_page": per_page}, max_pages):
            if run["id"] in seen_runs:
                continue
            seen_runs.add(run["id"])
            for job in get(f"{runs_path}/{run['id']}/jobs", {"filter": "latest", "per_page": 100}):
                item = {key: job.get(key) for key in JOB_FIELDS}
                item["run_id"] = run["id"]
                item["workflow_name"] = run.get("name")
                item["labels"] = list(job.get("labels") or [])
                item["steps"] = [{key: step.get(key) for key in ("name", "conclusion", "started_at", "completed_at")}
                                 for step in job.get("steps") or []]
                jobs.append(item)

    return {"repo": repo, "now": now.strftime(TIME_FORMAT), "runners": [dict(r) for r in runners], "jobs": jobs}


def error_state(repo, runners, now, error):
    """查 API 失败时的合成状态：assess() 看到 error 就产出 self-error，后面的输出 / 去重 / 推送照常走。"""
    return {"repo": repo, "now": now.strftime(TIME_FORMAT), "runners": [dict(r) for r in runners], "jobs": [],
            "error": f"查 Actions API 失败：{error}"}


# ---------------------------------------------------------------------------
# 演练样本（--scenario）
# ---------------------------------------------------------------------------

def scenario_state(name, now=None):
    """内置样本的 runner 名故意不叫真实机器，状态还带 drill=true（指纹加 drill- 前缀）：
    指纹不会和真实故障撞（去重按指纹算）。"""
    now = now or dt.datetime.now(dt.timezone.utc)

    def ago(minutes):
        return (now - dt.timedelta(minutes=minutes)).strftime(TIME_FORMAT)

    def clone(state):
        return json.loads(json.dumps(state))

    def job(job_id, run_id, job_name, status, labels, created, started=None, completed=None,
            conclusion=None, steps=(), runner_name=None):
        full_steps = [{"name": "Set up job", "conclusion": "success", "started_at": started, "completed_at": started},
                      *[{"name": s, "conclusion": "success", "started_at": started, "completed_at": started}
                        for s in steps],
                      {"name": "Complete job", "conclusion": "success", "started_at": completed,
                       "completed_at": completed}]
        return {"id": job_id, "run_id": run_id, "workflow_name": "w", "name": job_name, "status": status,
                "conclusion": conclusion, "created_at": created, "started_at": started, "completed_at": completed,
                "runner_name": runner_name, "labels": list(labels), "steps": full_steps}

    build, smoke = "ci-box-build", "ci-box-smoke"
    runners = [{"name": build, "label": "ci-build"}, {"name": smoke, "label": "ci-smoke"}]
    healthy = {
        "repo": "example/example", "now": now.strftime(TIME_FORMAT), "runners": runners,
        "jobs": [
            # run 2 在跑；run 1 排队 45 分钟，但能接它的 ci-box-build 正在忙（run 2）——正常排队
            job(11, 1, "Build", "queued", ["self-hosted", "ci-build"], ago(45)),
            job(12, 2, "Unit tests", "in_progress", ["self-hosted", "ci-build"], ago(13), started=ago(12),
                steps=("Build",), runner_name=build),
            # 跑过的：ci-box-build 上一次成功
            job(13, 3, "Build", "completed", ["self-hosted", "ci-build"], ago(600), started=ago(599),
                completed=ago(540), conclusion="success", steps=("Build",), runner_name=build),
            # 不归这里管的：GitHub 托管；带 self-hosted 但标签不属于任何已配置的 runner
            job(14, 3, "Release", "completed", ["ubuntu-latest"], ago(600), started=ago(599), completed=ago(580),
                conclusion="success", steps=("Build",), runner_name="github-hosted-1"),
            job(15, 4, "Linux thing", "queued", ["self-hosted", "nas"], ago(300)),
        ]}
    states = {"healthy": healthy}

    not_taking = clone(healthy)            # run 5 里没有在跑的 job，ci-box-smoke 空闲——没人接
    not_taking["jobs"].append(job(51, 5, "Local UI Smoke", "queued", ["self-hosted", "ci-smoke"], ago(50)))
    states["not-taking"] = not_taking

    hung = clone(healthy)
    hung["jobs"][1]["created_at"] = ago(131)
    hung["jobs"][1]["started_at"] = ago(130)
    states["hung"] = hung

    infra = clone(healthy)
    infra["jobs"] += [job(70 + i, 7 + i, "Local UI Smoke", "completed", ["self-hosted", "ci-smoke"], ago(400 - 60 * i),
                          started=ago(399 - 60 * i), completed=ago(398 - 60 * i), conclusion="failure",
                          runner_name=smoke) for i in range(3)]
    states["infra"] = infra

    states["self-error"] = error_state("example/example", runners, now, "GET https://api.github.com/x → HTTP 500")

    if name not in states:
        raise SystemExit(f"未知 scenario：{name}（可选：{' / '.join(states)}）")
    return dict(states[name], drill=True)


# ---------------------------------------------------------------------------
# 输出与推送
# ---------------------------------------------------------------------------

def write_outputs(pairs):
    """写 $GITHUB_OUTPUT（没设就不写）。值里带换行的用 heredoc 形式。"""
    path = os.environ.get("GITHUB_OUTPUT")
    if not path:
        return
    with open(path, "a", encoding="utf-8") as fh:
        for key, value in pairs:
            if "\n" in value:
                delimiter = f"EOF_{key}_{os.getpid()}"
                fh.write(f"{key}<<{delimiter}\n{value}\n{delimiter}\n")
            else:
                fh.write(f"{key}={value}\n")


def compose(report):
    return PUSH_TITLE, "；".join(p.text for p in report.problems)[:PUSH_BODY_LIMIT]


def jump_url_for(state):
    run_id = os.environ.get("GITHUB_RUN_ID")
    server = os.environ.get("GITHUB_SERVER_URL", "https://github.com")
    if run_id and os.environ.get("GITHUB_REPOSITORY"):
        return f"{server}/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{run_id}"
    return f"https://github.com/{state['repo']}/actions"


def push(push_url, title, body, jump_url, icon=ICON_URL, timeout=15, urlopen=urllib.request.urlopen):
    """GET <push_url>/<标题>/<正文>?icon&url&group。返回 HTTP 状态码；网络 / 非 2xx 抛异常，调用方自己兜。"""
    query = urllib.parse.urlencode({"icon": icon, "url": jump_url, "group": PUSH_GROUP})
    url = f"{push_url.rstrip('/')}/{urllib.parse.quote(title)}/{urllib.parse.quote(body)}?{query}"
    req = urllib.request.Request(url, headers={"User-Agent": "QuiteNote-CI"})
    with urlopen(req, timeout=timeout) as resp:
        return resp.getcode()


def notify(report, state, push_url):
    """按状态推送。退出码：0 = 推成功 / 没给地址只打印；3 = 推失败（HTTP 非 2xx 或异常）。"""
    title, body = compose(report)
    jump = jump_url_for(state)
    if not push_url:
        print(f"[dry] 会推送给手机：{title} / {body}（点击打开 {jump}）")
        return 0
    try:
        print(f"push http {push(push_url, title, body, jump)}")
    except Exception as e:              # 推不出去要告诉 workflow（它据此不记「今天提醒过了」）
        print(f"::warning::手机推送失败: {e}")
        return 3
    return 0


def print_report(report, state):
    if state.get("error"):
        print(f"心跳自己没跑成（{state['now']}）")
    else:
        print(f"检查了 {len(state['runners'])} 台 runner：{'、'.join(r['name'] for r in state['runners'])}"
              f"（{state['now']}），看了 {len(state['jobs'])} 个 job")
    unassigned = count_unassigned(state)
    if unassigned:
        print(f"有 {unassigned} 个自托管 job 的标签不属于任何已配置的 runner")
    if report.ok:
        print("都能接活，没有问题")
    for p in report.problems:
        print(f"::error title={p.code}::{p.text}")


# ---------------------------------------------------------------------------

def runner_args(parser):
    parser.add_argument("--runner", action="append", default=[], metavar="名字=标签",
                        help="要盯的 runner 和它独有的标签，可重复，也支持逗号分隔多对"
                             f"（默认 {DEFAULT_RUNNERS}）")


def split_runner_args(values):
    pairs = []
    for value in values:
        pairs.extend(x.strip() for x in value.split(",") if x.strip())
    return pairs


def resolve_runners(values):
    """命令行给的 --runner（没给就用默认）；每一段都可以是逗号分隔的多对。"""
    return parse_runners(split_runner_args(values) or split_runner_args([DEFAULT_RUNNERS]))


def main(argv=None):
    parser = Parser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    runner_args(parser)
    parser.add_argument("--stale-minutes", type=float, default=20.0)
    parser.add_argument("--hang-minutes", type=float, default=90.0)
    parser.add_argument("--consecutive", type=int, default=3)
    parser.add_argument("--now", help="ISO 时间（2026-12-05T15:25:00Z），默认取当前时间")
    parser.add_argument("--scenario",
                        help="演练：healthy / not-taking / hung / infra / self-error（不查 API）")
    parser.add_argument("--state-out", help="把查到的原始状态写成 JSON")
    parser.add_argument("--state-in", help="从 JSON 读状态，不查 API")
    parser.add_argument("--notify", action="store_true", help="按 --state-in 的状态判定并推送")
    parser.add_argument("--push-url", default="", help="推送地址（secrets.PHONE_PUSH_URL）；不给只打印")
    parser.add_argument("--api-root", default=os.environ.get("QN_HEALTH_API_ROOT") or API_ROOT,
                        help="Actions API 根地址（默认 https://api.github.com；环境变量 QN_HEALTH_API_ROOT 可改，自测指向本地服务）")
    args = parser.parse_args(argv)

    now = parse_time(args.now) if args.now else dt.datetime.now(dt.timezone.utc)
    try:
        runners = resolve_runners(args.runner)
    except ValueError as e:
        parser.error(str(e))

    if args.notify or (args.state_in and not args.scenario):
        if not args.state_in:
            parser.error("--notify 需要 --state-in")
        with open(args.state_in, encoding="utf-8") as fh:
            state = json.load(fh)
    elif args.scenario:
        state = scenario_state(args.scenario, now)
    else:
        if not args.repo:
            parser.error("没有 GITHUB_REPOSITORY，请用 --repo owner/name")
        if not os.environ.get("GITHUB_TOKEN"):
            parser.error("没有 GITHUB_TOKEN")
        try:
            state = fetch_state(os.environ["GITHUB_TOKEN"], args.repo, runners, now, api_root=args.api_root)
        except APIError as e:            # 不 exit 1 了事：做成一条 self-error，照常输出、去重、推送、变红
            state = error_state(args.repo, runners, now, e)

    report = assess(state, args.stale_minutes, args.hang_minutes, args.consecutive)
    if args.notify:
        return notify(report, state, args.push_url)

    print_report(report, state)
    if args.scenario and not report.ok:
        notify(report, state, "")        # 演练：只打印会推什么，不发
    if args.state_out:
        with open(args.state_out, "w", encoding="utf-8") as fh:
            json.dump(state, fh, ensure_ascii=False, indent=1)
    # 演练样本的指纹加前缀：去重的 cache key 和真实状态永远撞不上
    signature = ("drill-" if state.get("drill") else "") + report.signature
    write_outputs([("ok", "true" if report.ok else "false"), ("signature", signature),
                   ("day", parse_time(state["now"]).strftime("%Y-%m-%d")),
                   ("problems", "\n".join(p.text for p in report.problems))])
    return 2 if report.problems else 0


if __name__ == "__main__":
    sys.exit(main())

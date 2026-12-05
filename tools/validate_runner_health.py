#!/usr/bin/env python3
"""自托管 runner 心跳：定时问一次「这几台 runner 现在能不能接活」，不能就推手机。

为什么要有它：runner 目录里的 proxy-watch.sh 管代理不通、监听进程不在、监听进程被系统挂起；
但它自己坏了 / 机器关了 / 网全断了的时候没有任何东西会说——2026-11-30 → 12-03 冒烟闸门静默停摆
3 天就是这样（账本 ERR-20261203-001、ERR-20261205-001）。这个脚本跑在 GitHub 托管的 runner 上，
只读 Actions API，不碰任何一台自建机器；入口是 .github/workflows/runner-heartbeat.yml（每 6 小时）。

判定（每一条的坏样本在 tools/test_validate_runner_health.py）：
  missing      期望的 runner 没登记在仓库的 runner 列表里
  offline      期望的 runner 在 GitHub 那边不是 online（关机 / 断网 / 被系统挂起都长这样）
  not-taking   一个 job 排队超过 --stale-minutes，能接它的 runner 在线、空闲，却没有接
  no-runner    一个 self-hosted job 排队超过 --stale-minutes，仓库里没有带这些标签的 runner
  hung         期望的 runner 上有 job 跑了超过 --hang-minutes 还没完
  infra-fail   同一台期望的 runner 最近 --consecutive 个 job 都「没跑到任何业务步骤就失败」
               （只有 Set up job / Complete job 的失败 = 网络 / 环境问题；跑过业务步骤的红是代码红，不算）
不算问题的：
  - job 排队但能接它的 runner 正在忙（正常排队）
  - job 所在的 run 里还有 job 在跑（等上游依赖的 job 在 API 里也是 queued、计时从 run 创建算起，
    和「没人接」分不开——2026-12-05 实测 Tests 流水线里的「App Store flavor」就是这样）
  - GitHub 托管 runner 上的排队

    python3 tools/validate_runner_health.py                      # 查真实 API；有问题退出码 2
    python3 tools/validate_runner_health.py --scenario offline   # 用内置样本走失败路径，不查 API、不推
    python3 tools/validate_runner_health.py --state-out s.json  # 把查到的原始状态落盘，后面推送用
    python3 tools/validate_runner_health.py --notify --state-in s.json [--push-url URL]
                                                               # 按落盘的状态重新判定并推送；不给 --push-url 只打印

推送格式和 release.yml 的「Phone Push Notification」是同一套（GET <PHONE_PUSH_URL>/<标题>/<正文>?icon&url&group），
那边是一段内联 Python，改推送格式时两处一起改。推送是 best-effort：推不出去只打印警告。
同一个问题集合同一个 UTC 日只推一次（workflow 里按 signature 用 cache key 去重）。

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
DEFAULT_EXPECTED = "macos-heavy-main,quitenote-ui-xyz"
# runner 进程自己加的步骤；一个失败的 job 只有这些 = 没跑到任何业务步骤
SYSTEM_STEPS = {"Set up job", "Complete job"}
ICON_URL = ("https://image-clip.docker.19930810.xyz:8443/api/image"
            "?id=9fbb8374-8ef8-4557-9e2d-f42d469dcd9c&cx=-2&cy=-3&cw=127&ch=127")
PUSH_GROUP = "QuiteNote CI"
PUSH_TITLE = "Quite Note CI runner 接不了活"
TIME_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
PUSH_BODY_LIMIT = 300


class APIError(RuntimeError):
    pass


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


def labels_match(job_labels, runner_labels):
    """按 runs-on 的语义：job 的每个标签 runner 都得有。「self-hosted」这种泛标签不能拿来认亲——
    2026-12-05 自测踩到：按「有交集」算的话，另一台正忙的 runner 也带着 self-hosted，
    空闲 runner 不接活就被当成「正常排队」漏掉了。"""
    return {x.lower() for x in job_labels} <= {x.lower() for x in runner_labels}


def is_infra_failure(job):
    """没跑到任何业务步骤的失败才是基础设施故障；取消、跑过业务步骤的红都不算。"""
    if job.get("conclusion") != "failure":
        return False
    return not [step for step in job.get("steps") or [] if step not in SYSTEM_STEPS]


def stuck_queued_jobs(state, stale_minutes):
    """排队太久、又不能归因于「在忙 / 等上游」的 job，每个 run 只取最早的一个。

    等 job 的 run 里只要还有 job 在跑就整个跳过：等上游依赖的 job 和「没人接」在 API 里长得一样。
    """
    now = parse_time(state["now"])
    running_runs = {job["run_id"] for job in state["running_jobs"]}
    oldest = {}
    for job in state["queued_jobs"]:
        if job["run_id"] in running_runs:
            continue
        if minutes_between(now, parse_time(job["created_at"])) < stale_minutes:
            continue
        if job["run_id"] not in oldest or job["created_at"] < oldest[job["run_id"]]["created_at"]:
            oldest[job["run_id"]] = job
    return list(oldest.values())


def assess(state, stale_minutes=20.0, hang_minutes=90.0, consecutive=3):
    now = parse_time(state["now"])
    expected = list(state["expected"])
    by_name = {r["name"]: r for r in state["runners"]}
    problems = []

    # 1. 期望的 runner 都登记着、都在线
    for name in expected:
        runner = by_name.get(name)
        if runner is None:
            problems.append(Problem("missing", name, f"{name} 没有登记在仓库的 runner 列表里"))
        elif runner["status"] != "online":
            problems.append(Problem("offline", name, f"{name} 离线（GitHub 那边显示 {runner['status']}）"))

    # 2. 排队太久：能接它的 runner 在线却空闲 = 没人接活
    for job in stuck_queued_jobs(state, stale_minutes):
        age = minutes_between(now, parse_time(job["created_at"]))
        matching = [r for r in by_name.values() if labels_match(job["labels"], r["labels"])]
        if not matching:
            if any("self-hosted" in x.lower() for x in job["labels"]):
                problems.append(Problem(
                    "no-runner", job["name"],
                    f"「{job['name']}」排队 {age:.0f} 分钟，仓库里没有同时带标签 {'+'.join(job['labels'])} 的 runner"))
            continue                      # GitHub 托管 runner 上的排队不归这里管
        if any(r["busy"] for r in matching):
            continue                      # 正常排队：能接它的 runner 正在忙
        idle = [r["name"] for r in matching if r["status"] == "online" and not r["busy"]]
        if idle:
            problems.append(Problem(
                "not-taking", job["name"],
                f"「{job['name']}」排队 {age:.0f} 分钟，{'、'.join(idle)} 在线且空闲却没有接"))

    # 3. 期望的 runner 上跑太久的 job
    for job in state["running_jobs"]:
        if job["runner"] not in expected:
            continue
        age = minutes_between(now, parse_time(job["created_at"]))
        if age >= hang_minutes:
            problems.append(Problem(
                "hung", job["runner"],
                f"「{job['name']}」在 {job['runner']} 上已经跑了 {age:.0f} 分钟还没完"))

    # 4. 同一台 runner 接连「没跑到业务步骤就失败」
    for name in expected:
        history = sorted((j for j in state["recent_jobs"] if j["runner"] == name),
                         key=lambda j: j["created_at"], reverse=True)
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


def api_get_json(token, path, params=None, api_root=API_ROOT, urlopen=urllib.request.urlopen):
    """GET 并跟着 Link 头翻页；列表接口返回合并后的数组，单个对象原样返回。失败抛 APIError。"""
    headers = {"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
               "User-Agent": "QuiteNote-CI", "X-GitHub-Api-Version": "2022-11-28"}
    items, url, pages = [], f"{api_root}{path}", 0
    if params:
        url += "?" + urllib.parse.urlencode(params)
    while url:
        pages += 1
        if pages > 20:
            raise APIError(f"{path}: 翻页超过 20 页，放弃")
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
        url = next_link(link)
    return items


def fetch_state(token, repo, expected, now=None, api_root=API_ROOT, urlopen=urllib.request.urlopen):
    """查 runner 列表、排队 / 在跑的 job、最近跑完的 job，整理成 assess() 要的形状。"""
    now = now or dt.datetime.now(dt.timezone.utc)

    def get(path, params=None):
        return api_get_json(token, path, params, api_root=api_root, urlopen=urlopen)

    base = f"/repos/{repo}/actions"
    runs_path = base + "/runs"
    runners = [{"name": r["name"], "status": r["status"], "busy": bool(r["busy"]),
                "labels": [x["name"] for x in r["labels"]]} for r in get(base + "/runners")]

    def jobs_of(run):
        return get(f"{runs_path}/{run['id']}/jobs", {"filter": "latest", "per_page": 100})

    def describe(job, run):
        return {"name": job["name"], "labels": list(job.get("labels") or []), "run_id": run["id"],
                "created_at": job["created_at"], "workflow": run["name"], "url": run["html_url"]}

    queued_jobs, running_jobs = [], []
    for status in ("queued", "in_progress"):
        for run in get(runs_path, {"status": status, "per_page": 50}):
            for job in jobs_of(run):
                if job["status"] == "queued":
                    queued_jobs.append(describe(job, run))
                elif job["status"] == "in_progress":
                    item = describe(job, run)
                    item["runner"] = job.get("runner_name") or ""
                    running_jobs.append(item)

    recent_jobs = []
    for run in get(runs_path, {"status": "completed", "per_page": 20}):
        for job in jobs_of(run):
            if job.get("runner_name") in expected:
                recent_jobs.append({
                    "name": job["name"], "runner": job["runner_name"], "run_id": run["id"],
                    "created_at": job["created_at"], "conclusion": job.get("conclusion") or "",
                    "steps": [s["name"] for s in job.get("steps") or []], "url": run["html_url"]})

    return {"repo": repo, "now": now.strftime(TIME_FORMAT), "expected": list(expected), "runners": runners,
            "queued_jobs": queued_jobs, "running_jobs": running_jobs, "recent_jobs": recent_jobs}


# ---------------------------------------------------------------------------
# 演练样本（--scenario）
# ---------------------------------------------------------------------------

def scenario_state(name, now=None):
    """内置样本的 runner 名故意不叫真实机器：指纹不会和真实故障撞（去重按指纹算）。"""
    now = now or dt.datetime.now(dt.timezone.utc)

    def ago(minutes):
        return (now - dt.timedelta(minutes=minutes)).strftime(TIME_FORMAT)

    def clone(state):
        return json.loads(json.dumps(state))

    build, smoke = "ci-box-build", "ci-box-smoke"
    healthy = {
        "repo": "example/example", "now": now.strftime(TIME_FORMAT), "expected": [build, smoke],
        "runners": [
            {"name": build, "status": "online", "busy": True, "labels": ["self-hosted", "ci-build"]},
            {"name": smoke, "status": "online", "busy": False, "labels": ["self-hosted", "ci-smoke"]}],
        # run 1：排队 45 分钟，但能接它的 ci-box-build 正在忙（run 2）——正常排队
        "queued_jobs": [
            {"name": "Build", "labels": ["self-hosted", "ci-build"], "run_id": 1, "created_at": ago(45),
             "workflow": "w", "url": "https://example.invalid/1"}],
        "running_jobs": [
            {"name": "Unit tests", "labels": ["self-hosted", "ci-build"], "run_id": 2, "created_at": ago(12),
             "workflow": "w", "url": "https://example.invalid/2", "runner": build}],
        "recent_jobs": [
            {"name": "Build", "runner": build, "run_id": 3, "created_at": ago(600), "conclusion": "success",
             "steps": ["Set up job", "Build", "Complete job"], "url": "https://example.invalid/3"}],
    }
    states = {"healthy": healthy}

    offline = clone(healthy)
    offline["runners"][1]["status"] = "offline"
    states["offline"] = offline

    stale = clone(healthy)
    stale["queued_jobs"].append(          # run 4 里没有在跑的 job，ci-box-smoke 空闲——没人接
        {"name": "Local UI Smoke", "labels": ["self-hosted", "ci-smoke"], "run_id": 4, "created_at": ago(50),
         "workflow": "w", "url": "https://example.invalid/4"})
    states["stale-queue"] = stale

    hung = clone(healthy)
    hung["running_jobs"][0]["created_at"] = ago(130)
    states["hung"] = hung

    infra = clone(healthy)
    infra["recent_jobs"] = [
        {"name": "Build", "runner": smoke, "run_id": 5 + i, "created_at": ago(400 - 60 * i),
         "conclusion": "failure", "steps": ["Set up job", "Complete job"],
         "url": f"https://example.invalid/{5 + i}"} for i in range(3)]
    states["infra"] = infra

    if name not in states:
        raise SystemExit(f"未知 scenario：{name}（可选：{' / '.join(states)}）")
    return states[name]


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
    return f"https://github.com/{state['repo']}/settings/actions/runners"


def push(push_url, title, body, jump_url, icon=ICON_URL, timeout=15, urlopen=urllib.request.urlopen):
    """GET <push_url>/<标题>/<正文>?icon&url&group。返回 HTTP 状态码；网络 / 非 2xx 抛异常，调用方自己兜。"""
    query = urllib.parse.urlencode({"icon": icon, "url": jump_url, "group": PUSH_GROUP})
    url = f"{push_url.rstrip('/')}/{urllib.parse.quote(title)}/{urllib.parse.quote(body)}?{query}"
    req = urllib.request.Request(url, headers={"User-Agent": "QuiteNote-CI"})
    with urlopen(req, timeout=timeout) as resp:
        return resp.getcode()


def notify(report, state, push_url):
    title, body = compose(report)
    jump = jump_url_for(state)
    if not push_url:
        print(f"[dry] 会推送给手机：{title} / {body}（点击打开 {jump}）")
        return 0
    try:
        print(f"push http {push(push_url, title, body, jump)}")
    except Exception as e:              # 通知类操作，推不出去不影响判定结果
        print(f"::warning::手机推送异常: {e}")
    return 0


def print_report(report, state):
    print(f"检查了 {len(state['expected'])} 台 runner：{'、'.join(state['expected'])}（{state['now']}）")
    if report.ok:
        print("都能接活，没有问题")
    for p in report.problems:
        print(f"::error title={p.code}::{p.text}")


# ---------------------------------------------------------------------------

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY", ""))
    parser.add_argument("--expect", default=DEFAULT_EXPECTED, help="逗号分隔的 runner 名")
    parser.add_argument("--stale-minutes", type=float, default=20.0)
    parser.add_argument("--hang-minutes", type=float, default=90.0)
    parser.add_argument("--consecutive", type=int, default=3)
    parser.add_argument("--now", help="ISO 时间（2026-12-05T15:25:00Z），默认取当前时间")
    parser.add_argument("--scenario", help="演练：healthy / offline / stale-queue / hung / infra（不查 API）")
    parser.add_argument("--state-out", help="把查到的原始状态写成 JSON")
    parser.add_argument("--state-in", help="从 JSON 读状态，不查 API")
    parser.add_argument("--notify", action="store_true", help="按 --state-in 的状态判定并推送")
    parser.add_argument("--push-url", default="", help="推送地址（secrets.PHONE_PUSH_URL）；不给只打印")
    parser.add_argument("--api-root", default=os.environ.get("QN_HEALTH_API_ROOT") or API_ROOT,
                        help="Actions API 根地址（默认 https://api.github.com；环境变量 QN_HEALTH_API_ROOT 可改，自测指向本地服务）")
    args = parser.parse_args(argv)

    now = parse_time(args.now) if args.now else dt.datetime.now(dt.timezone.utc)
    expected = [x.strip() for x in args.expect.split(",") if x.strip()]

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
            state = fetch_state(os.environ["GITHUB_TOKEN"], args.repo, expected, now, api_root=args.api_root)
        except APIError as e:
            print(f"::error::查 Actions API 失败：{e}")
            return 1

    report = assess(state, args.stale_minutes, args.hang_minutes, args.consecutive)
    if args.notify:
        return notify(report, state, args.push_url)

    print_report(report, state)
    if args.scenario and not report.ok:
        notify(report, state, "")        # 演练：只打印会推什么，不发
    if args.state_out:
        with open(args.state_out, "w", encoding="utf-8") as fh:
            json.dump(state, fh, ensure_ascii=False, indent=1)
    write_outputs([("ok", "true" if report.ok else "false"), ("signature", report.signature),
                   ("day", parse_time(state["now"]).strftime("%Y-%m-%d")),
                   ("problems", "\n".join(p.text for p in report.problems))])
    return 2 if report.problems else 0


if __name__ == "__main__":
    sys.exit(main())

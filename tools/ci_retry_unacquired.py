#!/usr/bin/env python3
"""托管 runner 的「没被接走」自动重试。

为什么要有它（2026-12-24 实测）：CI 从自托管 runner 挪到 GitHub 托管 macOS（#260）之后，
公共仓库的免费 macOS 机器在高峰时段很紧——排队的 job 等满约 15 分钟还没分到机器，GitHub 会直接
把它取消（日志：The job was not acquired by Runner of type hosted even after multiple attempts）。
当天下午 24 个 macOS job 里 13 个是这样被取消的，同一个 run 里的其它 job 照常跑完。
GitHub 自己不会重试，流水线就停在红上，要人手动点「Re-run failed jobs」。

这个脚本跑在 GitHub 托管的 ubuntu 上，定时扫最近的 run：有「没被接走」的 job、重试次数还没用完的，
对它重跑失败的 job。入口是 .github/workflows/ci-retry.yml（每 20 分钟）。定时 workflow 只从默认分支
触发，所以合并进 main 之后才生效。

指纹（判定是纯函数 decide，坏样本在 tools/test_ci_retry_unacquired.py）：
  unacquired   job 的结论是 cancelled、**一个步骤都没跑**（steps 为空）、从创建到被取消等了不少于
               --wait-minutes（默认 10 分钟）。被新提交顶掉的 run（concurrency 取消）几秒到几分钟就
               取消了，而且跑过 Set up job / 检出代码——两条都不满足，不算

重跑的条件，缺一不重跑：
  - run 已经结束（没结束的不动：里面可能还有 job 在排队，让它自己跑）
  - push / pull_request 触发的（定时、手动的各有各的节奏）
  - run_attempt 还没到 --max-attempts（默认 3，workflow 里给的是 8）：一直接不到活的也不无限重试。
       一趟排队到被取消是 15 分钟，8 趟约两个小时——2026-12-24 下午那次抢不到机器持续了三个半小时，
       再长就人工看一眼
  - 这个分支现在的 head 还是这个 run 的 head_sha：有新提交的旧 run 不重跑，新提交自己会触发新一轮
    （查不到分支时——分支已删——按「有新提交」处理，不重跑）

局限：
  - 在队列里等了十分钟以上、被人手动取消的 job 和「没被接走」长得一模一样，会被重跑。
    --max-attempts 兜底，最多多跑两次
  - 只重跑失败的 job：同一个 run 里已经成功的 job 不动（rerun-failed-jobs 的语义）

    python3 tools/ci_retry_unacquired.py                       # 查真实 API 并重跑
    python3 tools/ci_retry_unacquired.py --dry-run             # 只打印会重跑哪些
                                                                 #   --max-attempts N  每个 run 最多跑几趟（默认 3）
    python3 tools/ci_retry_unacquired.py --verbose             # 不重跑的也打印一行原因
    python3 tools/ci_retry_unacquired.py --scenario mixed      # 用内置样本走一遍判定，不查 API

令牌读 GH_TOKEN 或 GITHUB_TOKEN（workflow 里传 github.token，要 actions: write），
仓库读 GH_REPO 或 GITHUB_REPOSITORY，或者用 --repo owner/name 给。
退出码：0 = 跑完了（重跑了几条都算）；1 = 用法错误；2 = 查 API 失败。
"""
import argparse
import datetime as dt
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

API_ROOT = "https://api.github.com"
TIME_FORMAT = "%Y-%m-%dT%H:%M:%SZ"
RETRYABLE_EVENTS = ("push", "pull_request")


def parse_time(text):
    return dt.datetime.strptime(text, TIME_FORMAT).replace(tzinfo=dt.timezone.utc)


def is_unacquired(job, wait_minutes):
    """这个 job 是不是「排队等够了 --wait-minutes，一步没跑就被取消」"""
    if job.get("conclusion") != "cancelled" or job.get("steps"):
        return False
    try:
        waited = (parse_time(job["completed_at"]) - parse_time(job["created_at"])).total_seconds() / 60
    except (KeyError, TypeError, ValueError):
        return False
    return waited >= wait_minutes


def decide(run, jobs, head_sha, max_attempts, wait_minutes):
    """这个 run 要不要重跑。返回 (要不要, 理由, 没被接走的 job 名字)"""
    if run.get("status") != "completed":
        return False, "还没结束", []
    if run.get("event") not in RETRYABLE_EVENTS:
        return False, f"不是 push / PR 触发（{run.get('event')}）", []
    attempt = int(run.get("run_attempt") or 1)
    if attempt >= max_attempts:
        return False, f"已经跑了 {attempt} 次，不再重试", []
    if run.get("head_sha") != head_sha:
        return False, "分支已经有新提交（或已删除）", []
    unacquired = [job for job in jobs if is_unacquired(job, wait_minutes)]
    if not unacquired:
        return False, "没有被取消的空 job", []
    return True, f"第 {attempt} 次没接走，重跑失败的 job", [job.get("name", "?") for job in unacquired]


class GitHub:
    """只用到四个接口：列 run、列 job、看分支 head、重跑失败的 job"""

    def __init__(self, repo, token, api_root=API_ROOT):
        self.repo, self.token, self.api_root = repo, token, api_root.rstrip("/")

    def _request(self, method, path):
        req = urllib.request.Request(self.api_root + path, method=method, headers={
            "Accept": "application/vnd.github+json", "Authorization": f"Bearer {self.token}",
            "User-Agent": "quite-note-ci-retry"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            body = resp.read().decode("utf-8")
            return json.loads(body) if body else None

    def list_runs(self, since, now):
        """最近更新的 push / PR run（按 id 去重，新到旧）"""
        seen = {}
        for event in RETRYABLE_EVENTS:
            page = 1
            while page <= 4:
                data = self._request("GET", f"/repos/{self.repo}/actions/runs?per_page=50&page={page}&event={event}")
                runs = data.get("workflow_runs", [])
                for run in runs:
                    if parse_time(run["updated_at"]) >= since:
                        seen[run["id"]] = run
                # runs 按创建时间新到旧；翻到比 since 还老的一页就不用再翻了
                if len(runs) < 50 or parse_time(runs[-1]["created_at"]) < since:
                    break
                page += 1
        return sorted(seen.values(), key=lambda r: r["created_at"], reverse=True)

    def list_jobs(self, run_id):
        page, out = 1, []
        while page <= 3:
            data = self._request("GET", f"/repos/{self.repo}/actions/runs/{run_id}/jobs?per_page=100&page={page}")
            jobs = data.get("jobs", [])
            out.extend(jobs)
            if len(jobs) < 100:
                break
            page += 1
        return out

    def branch_head(self, branch):
        """分支现在的 head；分支不存在返回 None"""
        try:
            return self._request("GET", f"/repos/{self.repo}/branches/{urllib.parse.quote(branch)}")["commit"]["sha"]
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise

    def rerun_failed(self, run_id):
        """重跑失败的 job。这个 run 已经在重跑了（前后两轮撞车）时 GitHub 回 409 / 422，不算错，返回 False"""
        try:
            self._request("POST", f"/repos/{self.repo}/actions/runs/{run_id}/rerun-failed-jobs")
            return True
        except urllib.error.HTTPError as error:
            if error.code in (409, 422):
                return False
            raise


def run(api, since, now, max_attempts, wait_minutes, dry_run=False, verbose=False, out=None):
    """扫一遍。返回 (重跑了几条, 跳过几条)"""
    out = out or sys.stdout     # 不写进默认参数：默认参数在定义时就绑定了当时的 stdout，测试里重定向不到
    rerun, skipped = 0, 0
    for run_ in sorted(api.list_runs(since, now), key=lambda r: r["created_at"]):
        jobs = api.list_jobs(run_["id"])
        head = api.branch_head(run_["head_branch"])
        again, reason, names = decide(run_, jobs, head, max_attempts, wait_minutes)
        if not again:
            skipped += 1
            if verbose:
                print(f"跳过 {run_['name']} #{run_['run_number']}（{run_['head_branch']} {run_['head_sha'][:7]}）：{reason}", file=out)
            continue
        print(f"重跑 {run_['name']} #{run_['run_number']}（{run_['head_branch']} {run_['head_sha'][:7]}）：{reason}；"
              f"没被接走：{'、'.join(names)}{'（演练，不真跑）' if dry_run else ''}", file=out)
        if not dry_run and not api.rerun_failed(run_["id"]):
            print(f"  {run_['name']} #{run_['run_number']} 已经在重跑了，这一轮不动它", file=out)
            continue
        rerun += 1
    return rerun, skipped


def scenario_state(name, now):
    """内置样本：几条 run 和它们各自的 job / 分支 head（测试和 --scenario 用）"""
    old = (now - dt.timedelta(minutes=40)).strftime(TIME_FORMAT)
    fresh = (now - dt.timedelta(minutes=5)).strftime(TIME_FORMAT)
    gone = (now - dt.timedelta(minutes=14)).strftime(TIME_FORMAT)
    unacquired = {"name": "Unit tests (GitHub-hosted macos-15)", "conclusion": "cancelled", "steps": [], "created_at": old, "completed_at": gone}
    empty = {"name": "build-macos", "conclusion": "cancelled", "steps": [{"name": "Set up job", "conclusion": "cancelled"}], "created_at": fresh, "completed_at": gone}
    ok = {"name": "Release flavor", "conclusion": "success", "steps": [{"name": "Set up job", "conclusion": "success"}], "created_at": old, "completed_at": (now - dt.timedelta(minutes=10)).strftime(TIME_FORMAT)}
    base = {"status": "completed", "event": "pull_request", "run_attempt": 1, "head_branch": "ci/github-hosted-runners",
            "head_sha": "b" * 40, "name": "Tests", "run_number": 1, "created_at": old, "updated_at": (now - dt.timedelta(minutes=1)).strftime(TIME_FORMAT)}
    return {
        "mixed": [(dict(base, id=1), [unacquired, ok], "b" * 40),          # 重跑：一条没接走、一条成功
                  (dict(base, id=2, run_attempt=3), [unacquired], "b" * 40),   # 不重跑：次数用完
                  (dict(base, id=4, run_attempt=2), [unacquired], "c" * 40),   # 不重跑：分支已有新提交
                  (dict(base, id=3), [empty], "b" * 40)],                  # 不重跑：被新提交顶掉的
        "healthy": [(dict(base, id=1), [ok], "b" * 40)],
    }[name]


def main(argv=None):
    parser = argparse.ArgumentParser(description="托管 runner 的「没被接走」自动重试")
    parser.add_argument("--since-minutes", type=int, default=120, help="只看最近这么多分钟内更新过的 run")
    parser.add_argument("--max-attempts", type=int, default=3, help="每个 run 最多跑几趟")
    parser.add_argument("--wait-minutes", type=int, default=10, help="排队等了这么久才被取消的才算没被接走")
    parser.add_argument("--dry-run", action="store_true", help="只打印会重跑哪些，不真重跑")
    parser.add_argument("--verbose", action="store_true", help="不重跑的也打印一行原因")
    parser.add_argument("--scenario", choices=sorted(("mixed", "healthy")), help="用内置样本走一遍判定，不查 API")
    parser.add_argument("--repo", help="owner/name；不给就读 GH_REPO / GITHUB_REPOSITORY")
    args = parser.parse_args(argv)
    if args.scenario:
        now = dt.datetime(2026, 12, 24, 16, 0, tzinfo=dt.timezone.utc)
        for run_, jobs, head in scenario_state(args.scenario, now):
            again, reason, names = decide(run_, jobs, head, args.max_attempts, args.wait_minutes)
            print(f"{'重跑' if again else '跳过'} #{run_['id']}：{reason} {'、'.join(names)}")
        return 0
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    repo = args.repo or os.environ.get("GH_REPO") or os.environ.get("GITHUB_REPOSITORY")
    if not token or not repo:
        print("错误：缺令牌（GH_TOKEN / GITHUB_TOKEN）或仓库名（--repo / GH_REPO / GITHUB_REPOSITORY）", file=sys.stderr)
        return 1
    now = dt.datetime.now(dt.timezone.utc)
    try:
        rerun, skipped = run(GitHub(repo, token), now - dt.timedelta(minutes=args.since_minutes), now,
                             args.max_attempts, args.wait_minutes, args.dry_run, args.verbose)
    except (urllib.error.URLError, OSError, KeyError, ValueError) as error:
        print(f"查 Actions API 失败：{error!r}", file=sys.stderr)
        return 2
    print(f"重试了 {rerun} 条 run，{skipped} 条不用管")
    return 0


if __name__ == "__main__":
    sys.exit(main())

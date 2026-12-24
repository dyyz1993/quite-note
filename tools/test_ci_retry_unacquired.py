#!/usr/bin/env python3
"""tools/ci_retry_unacquired.py 的自测：判定是好样本过、已知坏样本红；整条链路用本地 HTTP 服务造假 Actions API。

    python3 -m unittest discover -s tools -p 'test_ci_retry_unacquired.py' -v

不碰真实 Actions API：重跑的断言看的是本地服务收到的 POST。
"""
import contextlib
import datetime as dt
import importlib.util
import io
import json
import threading
import unittest
import unittest.mock
import urllib.error
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "ci_retry_unacquired", Path(__file__).resolve().parent / "ci_retry_unacquired.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

NOW = dt.datetime(2026, 12, 24, 16, 0, tzinfo=dt.timezone.utc)


def at(minutes_ago):
    return (NOW - dt.timedelta(minutes=minutes_ago)).strftime(c.TIME_FORMAT)


def job(name, conclusion="cancelled", steps=None, waited=14):
    """一个 job。waited = 从创建到结束等了几分钟"""
    return {"name": name, "conclusion": conclusion, "steps": steps or [], "created_at": at(waited), "completed_at": at(0)}


def run_(id=1, **overrides):
    base = {"id": id, "status": "completed", "conclusion": "failure", "event": "pull_request", "run_attempt": 1,
            "head_branch": "ci/x", "head_sha": "b" * 40, "name": "Tests", "run_number": 7,
            "created_at": at(40), "updated_at": at(2)}
    base.update(overrides)
    return base


UNACQUIRED = job("Unit tests (GitHub-hosted macos-15)")
HEAD = "b" * 40


class DecideTests(unittest.TestCase):
    def decide(self, r, jobs, head=HEAD, max_attempts=3, wait_minutes=10):
        return c.decide(r, jobs, head, max_attempts, wait_minutes)

    def testRerunsARunWithANeverAcquiredJob(self):
        again, reason, names = self.decide(run_(), [UNACQUIRED, job("Release flavor", "success", [{"name": "Set up job"}])])
        self.assertTrue(again, reason)
        self.assertEqual(names, ["Unit tests (GitHub-hosted macos-15)"])

    def testStopsAtMaxAttempts(self):
        self.assertTrue(self.decide(run_(run_attempt=2), [UNACQUIRED])[0], "第二趟还没接走：还允许再跑一趟")
        again, reason, _ = self.decide(run_(run_attempt=3), [UNACQUIRED])
        self.assertFalse(again, "跑满三趟还接不到活，不能无限重试")
        self.assertIn("3", reason)

    def testSkipsWhenTheBranchMovedOn(self):
        self.assertFalse(self.decide(run_(), [UNACQUIRED], head="c" * 40)[0], "分支有新提交：旧 run 不重跑")
        self.assertFalse(self.decide(run_(), [UNACQUIRED], head=None)[0], "分支已删除：不重跑")

    def testASupersededRunIsNotUnacquired(self):
        # 被新提交顶掉的：几秒内取消，但跑过 Set up job
        superseded = job("build-macos", steps=[{"name": "Set up job", "conclusion": "cancelled"}], waited=1)
        self.assertFalse(self.decide(run_(conclusion="cancelled"), [superseded])[0])

    def testACancelledJobThatWaitedTooLittleIsIgnored(self):
        self.assertFalse(self.decide(run_(), [job("x", waited=4)])[0], "只等了 4 分钟就取消的不算没被接走")
        self.assertTrue(self.decide(run_(), [job("x", waited=4)], wait_minutes=3)[0], "线降到 3 分钟就算")

    def testLeavesRunningRunsAlone(self):
        self.assertFalse(self.decide(run_(status="in_progress"), [UNACQUIRED])[0], "没结束的 run 不动")

    def testOnlyPushAndPullRequestRuns(self):
        for event in ("schedule", "workflow_dispatch"):
            self.assertFalse(self.decide(run_(event=event), [UNACQUIRED])[0], event)
        self.assertTrue(self.decide(run_(event="push"), [UNACQUIRED])[0])

    def testGarbageTimestampsAreNotUnacquired(self):
        for bad in ({"name": "x", "conclusion": "cancelled", "steps": []},
                    dict(job("x"), completed_at="not a time")):
            self.assertFalse(c.is_unacquired(bad, 10), bad)


class _API(BaseHTTPRequestHandler):
    """假的 Actions API：runs / jobs / branches / rerun-failed-jobs"""
    runs = []
    jobs = {}
    heads = {}
    posts = []
    fail = set()     # 这些路径一律回 500

    def log_message(self, *args):
        pass

    def _send(self, payload, status=200):
        body = json.dumps(payload).encode("utf-8") if payload is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path in self.fail:
            self._send({"message": "boom"}, 500)
            return
        if path.endswith("/actions/runs"):
            self._send({"workflow_runs": self.runs})
        elif path.endswith("/jobs"):
            self._send({"jobs": self.jobs.get(path.split("/")[-2], [])})
        elif "/branches/" in path:
            branch = urllib.parse.unquote(path.split("/branches/", 1)[1])     # 分支名里有斜杠
            sha = self.heads.get(branch)
            self._send({"commit": {"sha": sha}} if sha else {"message": "Not Found"}, 200 if sha else 404)
        else:
            self._send({"message": "nope"}, 404)

    busy = set()      # 这些 run「已经在重跑了」：回 409

    def do_POST(self):
        self.posts.append(self.path)
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        run = self.path.split("/")[-2]
        self._send(None, 409 if run in self.busy else 201)


class RunTests(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), _API)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        _API.posts = []
        _API.fail = set()
        _API.busy = set()
        _API.runs = [run_(1), run_(2, run_attempt=3), run_(3, head_branch="gone"), run_(4, status="queued")]
        _API.jobs = {"1": [UNACQUIRED], "2": [UNACQUIRED], "3": [UNACQUIRED], "4": [UNACQUIRED]}
        _API.heads = {"ci/x": HEAD}
        self.api = c.GitHub("owner/repo", "t0ken", f"http://127.0.0.1:{self.server.server_port}")

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def testRerunsOnlyTheEligibleRun(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rerun, skipped = c.run(self.api, NOW - dt.timedelta(hours=2), NOW, 3, 10)
        self.assertEqual((rerun, skipped), (1, 3), out.getvalue())
        self.assertEqual(_API.posts, ["/repos/owner/repo/actions/runs/1/rerun-failed-jobs"])
        self.assertIn("重跑 Tests #7", out.getvalue())

    def testDryRunPrintsButNeverPosts(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            c.run(self.api, NOW - dt.timedelta(hours=2), NOW, 3, 10, dry_run=True)
        self.assertEqual(_API.posts, [], "演练不许真重跑")
        self.assertIn("演练", out.getvalue())

    def testOldRunsAreNotEvenLookedAt(self):
        _API.runs = [run_(9, updated_at=at(500))]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            c.run(self.api, NOW - dt.timedelta(hours=2), NOW, 3, 10)
        self.assertEqual(_API.posts, [])
        self.assertEqual(out.getvalue(), "")

    def testARunThatIsAlreadyBeingRerunIsLeftAlone(self):
        # workflow_run 会让几轮重试前后脚到：GitHub 对同一个 run 的第二次重跑请求回 409，不算错
        _API.busy = {"1"}
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rerun, skipped = c.run(self.api, NOW - dt.timedelta(hours=2), NOW, 3, 10)
        self.assertEqual(_API.posts, ["/repos/owner/repo/actions/runs/1/rerun-failed-jobs"])
        self.assertEqual((rerun, skipped), (0, 3), "已经在重跑的不算这一轮重跑的")
        self.assertIn("已经在重跑", out.getvalue())

    def testApiErrorsSurfaceInsteadOfBeingSwallowed(self):
        _API.fail = {"/repos/owner/repo/actions/runs/1/jobs"}
        with self.assertRaises(urllib.error.HTTPError):
            c.run(self.api, NOW - dt.timedelta(hours=2), NOW, 3, 10)


class MainTests(unittest.TestCase):
    def testScenarioWalksTheDecisionWithoutTheAPI(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = c.main(["--scenario", "mixed"])
        self.assertEqual(code, 0)
        text = out.getvalue()
        self.assertEqual(text.count("重跑 #"), 1, text)
        self.assertEqual(text.count("跳过 #"), 3, text)

    def testMissingTokenIsAUsageError(self):
        err = io.StringIO()
        with unittest.mock.patch.dict("os.environ", {"GH_TOKEN": "", "GITHUB_TOKEN": "", "GH_REPO": "", "GITHUB_REPOSITORY": ""}, clear=True):
            code = c.main(["--repo", "owner/repo"])
        self.assertEqual(code, 1)

if __name__ == "__main__":
    unittest.main()

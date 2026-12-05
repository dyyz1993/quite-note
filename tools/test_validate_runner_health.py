#!/usr/bin/env python3
"""tools/validate_runner_health.py 的自测：内置样本 + 本地 HTTP 服务造假 API / 假推送端，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_runner_health.py' -v

不碰真实 Actions API，也不往手机推：推送断言看的是本地服务收到的请求。
"""
import contextlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import unittest
import unittest.mock as mock
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "validate_runner_health", Path(__file__).resolve().parent / "validate_runner_health.py")
v = importlib.util.module_from_spec(spec)
spec.loader.exec_module(v)

NOW = "2026-12-05T15:25:00Z"
BUILD, SMOKE = "ci-box-build", "ci-box-smoke"


def state(name="healthy"):
    """每个用例拿一份独立的样本（runner 名和真实机器不同）。"""
    return v.scenario_state(name, v.parse_time(NOW))


def job(name, labels, run_id, minutes_ago, **extra):
    item = {"name": name, "labels": labels, "run_id": run_id,
            "created_at": (v.parse_time(NOW) - v.dt.timedelta(minutes=minutes_ago)).strftime(v.TIME_FORMAT),
            "workflow": "w", "url": f"https://example.invalid/{run_id}"}
    item.update(extra)
    return item


def codes(a_state, **thresholds):
    return sorted(p.code for p in v.assess(a_state, **thresholds).problems)


class AssessTests(unittest.TestCase):
    def test_healthy_sample_has_no_problems(self):
        self.assertEqual(codes(state()), [])

    def test_each_scenario_raises_exactly_its_named_problem(self):
        self.assertEqual(codes(state("offline")), ["offline"])
        self.assertEqual(codes(state("stale-queue")), ["not-taking"])
        self.assertEqual(codes(state("hung")), ["hung"])
        self.assertEqual(codes(state("infra")), ["infra-fail"])

    def test_runner_missing_from_the_repo(self):
        s = state()
        s["runners"] = [r for r in s["runners"] if r["name"] != SMOKE]
        self.assertEqual(codes(s), ["missing"])

    def test_queue_behind_a_busy_runner_is_normal(self):
        s = state()
        s["queued_jobs"].append(job("Build again", ["self-hosted", "ci-build"], 7, 300))
        self.assertEqual(codes(s), [])

    def test_job_waiting_on_a_running_sibling_is_not_stuck(self):
        # 等上游依赖的 job 在 API 里也是 queued、从 run 创建就开始计时（Tests 流水线的「App Store flavor」实测如此）；
        # 它的标签对着空闲的 ci-box-smoke，也不能报成「没人接」
        s = state()
        s["queued_jobs"].append(job("App Store flavor", ["self-hosted", "ci-smoke"], 2, 45))
        self.assertEqual(codes(s), [])

    def test_fresh_queue_is_fine_and_old_queue_on_an_idle_runner_is_not(self):
        s = state()
        s["queued_jobs"].append(job("Local UI Smoke", ["self-hosted", "ci-smoke"], 5, 19))
        self.assertEqual(codes(s), [])
        s["queued_jobs"][-1]["created_at"] = job("x", [], 5, 21)["created_at"]
        self.assertEqual(codes(s), ["not-taking"])

    def test_one_alert_per_run(self):
        s = state()
        s["queued_jobs"] += [job("Smoke a", ["self-hosted", "ci-smoke"], 5, 60),
                             job("Smoke b", ["self-hosted", "ci-smoke"], 5, 90)]
        self.assertEqual(codes(s), ["not-taking"])
        self.assertIn("90", v.assess(s).problems[0].text)      # 报的是最早的那个

    def test_self_hosted_job_no_runner_can_take(self):
        s = state()
        s["queued_jobs"].append(job("Linux thing", ["self-hosted", "nas"], 6, 40))
        self.assertEqual(codes(s), ["no-runner"])
        # 泛标签 self-hosted 两台都有，但 job 还要 ci-smoke + arm64，没有 runner 带全
        s["queued_jobs"][-1]["labels"] = ["self-hosted", "ci-smoke", "arm64"]
        self.assertEqual(codes(s), ["no-runner"])

    def test_job_labels_identify_the_runner_not_just_self_hosted(self):
        # 坏样本：按「有交集」匹配时，另一台正忙的 runner 也带 self-hosted，空闲 runner 不接活就被漏掉
        s = state("stale-queue")
        problems = v.assess(s).problems
        self.assertEqual([p.code for p in problems], ["not-taking"])
        self.assertIn(SMOKE, problems[0].text)
        self.assertNotIn(BUILD, problems[0].text)

    def test_queue_on_github_hosted_runners_is_none_of_our_business(self):
        s = state()
        s["queued_jobs"].append(job("Release", ["macos-15"], 6, 400))
        self.assertEqual(codes(s), [])

    def test_hung_job_threshold_and_scope(self):
        s = state()
        s["running_jobs"][0]["created_at"] = job("x", [], 0, 89)["created_at"]
        self.assertEqual(codes(s), [])
        s["running_jobs"][0]["created_at"] = job("x", [], 0, 91)["created_at"]
        self.assertEqual(codes(s), ["hung"])
        s["running_jobs"][0]["runner"] = "some-other-runner"
        self.assertEqual(codes(s), [])

    def test_infra_failures_must_be_consecutive(self):
        def history(conclusions, steps=("Set up job", "Complete job")):
            return [{"name": "Build", "runner": SMOKE, "run_id": 10 + i,
                     "created_at": job("x", [], 0, 300 - 60 * i)["created_at"],
                     "conclusion": c, "steps": list(steps), "url": "https://example.invalid/x"}
                    for i, c in enumerate(conclusions)]

        s = state()
        s["recent_jobs"] = history(["failure", "failure", "failure"])
        self.assertEqual(codes(s), ["infra-fail"])
        s["recent_jobs"] = history(["failure", "failure"])
        self.assertEqual(codes(s), [])
        s["recent_jobs"] = history(["failure", "success", "failure"])
        self.assertEqual(codes(s), [])
        s["recent_jobs"] = history(["failure", "cancelled", "failure"])
        self.assertEqual(codes(s), [])
        # 跑过业务步骤才红的 = 代码红，不是基础设施
        s["recent_jobs"] = history(["failure", "failure", "failure"], ("Set up job", "Build", "Complete job"))
        self.assertEqual(codes(s), [])
        # 最新 3 个都是基础设施失败，更早是成功：仍要报（清单按从旧到新给）
        s["recent_jobs"] = history(["success", "failure", "failure", "failure"])
        self.assertEqual(codes(s), ["infra-fail"])

    def test_infra_failures_on_other_runners_do_not_count(self):
        s = state("infra")
        s["recent_jobs"] = [dict(j, runner="some-other-runner") for j in s["recent_jobs"]]
        self.assertEqual(codes(s), [])

    def test_signature_tracks_the_problem_set_not_the_wording(self):
        ok = v.assess(state())
        self.assertEqual(ok.problems, [])
        offline = v.assess(state("offline"))
        stale = v.assess(state("stale-queue"))
        self.assertNotEqual(offline.signature, stale.signature)
        again = v.assess(state("offline"))
        again.problems[0].text = "换了一种说法"
        self.assertEqual(offline.signature, again.signature)
        both = v.assess(state())
        both.problems = stale.problems + offline.problems
        self.assertEqual(both.signature, v.Report(offline.problems + stale.problems).signature)


class FakeServer:
    """本地 HTTP 服务：按 (method, path) 给响应，可选 Link 头；收到的请求都记在 self.requests。"""

    def __init__(self, routes):
        self.routes, self.requests = routes, []
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                parsed = urllib.parse.urlsplit(self.path)
                route = owner.routes.get((parsed.path, parsed.query), owner.routes.get(parsed.path))
                if route is None:                       # 推送地址的路径里带着标题正文：按最长前缀找
                    prefixes = [k for k in owner.routes if isinstance(k, str) and parsed.path.startswith(k)]
                    route = owner.routes[max(prefixes, key=len)] if prefixes else (404, {"message": "no route"}, {})
                status, body, headers = route
                owner.requests.append({"path": parsed.path, "query": parsed.query,
                                       "headers": dict(self.headers)})
                payload = json.dumps(body).encode() if isinstance(body, (dict, list)) else body
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                for key, value in headers.items():
                    self.send_header(key, value)
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def stop(self):
        self.server.shutdown()
        self.server.server_close()


def run_records(run_id, status):
    return {"id": run_id, "name": "w", "status": status, "html_url": f"https://example.invalid/runs/{run_id}"}


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)

    def test_list_endpoints_follow_the_link_header(self):
        server = FakeServer({"/repos/o/r/actions/runners": (200, {"total_count": 2, "runners": [{"name": "a"}]}, {})})
        self.addCleanup(server.stop)
        # 端口要等服务起来才知道：先起服务，再把带真实端口的 Link 头换进去
        page2 = "/repos/o/r/actions/runners?page=2"
        server.routes["/repos/o/r/actions/runners"] = (
            200, {"total_count": 2, "runners": [{"name": "a"}]},
            {"Link": f'<{server.url}{page2}>; rel="next"'})
        server.routes[("/repos/o/r/actions/runners", "page=2")] = (
            200, {"total_count": 2, "runners": [{"name": "b"}]}, {"Link": f'<{server.url}/x>; rel="last"'})
        self.assertEqual(v.api_get_json("t", "/repos/o/r/actions/runners", api_root=server.url),
                         [{"name": "a"}, {"name": "b"}])
        self.assertEqual(len(server.requests), 2)
        self.assertEqual(server.requests[0]["headers"].get("Authorization"), "Bearer t")

    def test_single_object_and_errors(self):
        server = FakeServer({"/repos/o/r/actions/runs/1": (200, {"id": 1, "name": "w"}, {}),
                             "/repos/o/r/boom": (500, {"message": "nope"}, {}),
                             "/repos/o/r/notjson": (200, b"nope", {})})
        self.addCleanup(server.stop)
        self.assertEqual(v.api_get_json("t", "/repos/o/r/actions/runs/1", api_root=server.url),
                         {"id": 1, "name": "w"})
        with self.assertRaises(v.APIError):
            v.api_get_json("t", "/repos/o/r/boom", api_root=server.url)
        with self.assertRaises(v.APIError):
            v.api_get_json("t", "/repos/o/r/notjson", api_root=server.url)
        with self.assertRaises(v.APIError):
            v.api_get_json("t", "/repos/o/r/actions/runners", api_root="http://127.0.0.1:9")

    def test_fetch_state_shapes_the_api_into_what_assess_reads(self):
        def run_job(name, status, conclusion=None, runner_name=None, steps=None):
            return {"name": name, "status": status, "conclusion": conclusion, "runner_name": runner_name,
                    "created_at": "2026-12-05T15:00:00Z", "labels": ["self-hosted", "ci-smoke"], "steps": steps or []}

        server = FakeServer({
            "/repos/o/r/actions/runners": (200, {"total_count": 1, "runners": [
                {"name": SMOKE, "status": "online", "busy": False, "labels": [{"name": "self-hosted"}, {"name": "ci-smoke"}]}]}, {}),
            "/repos/o/r/actions/runs": (200, {"total_count": 1, "runs": []}, {}),
            "/repos/o/r/actions/runs/10/jobs": (200, {"total_count": 2, "jobs": [
                run_job("Queued", "queued"), run_job("Pending", "pending")]}, {}),
            "/repos/o/r/actions/runs/11/jobs": (200, {"total_count": 1, "jobs": [
                run_job("Running", "in_progress", runner_name=SMOKE)]}, {}),
            "/repos/o/r/actions/runs/12/jobs": (200, {"total_count": 2, "jobs": [
                run_job("Done on smoke", "completed", "failure", runner_name=SMOKE,
                        steps=[{"name": "Set up job"}, {"name": "Complete job"}]),
                run_job("Done elsewhere", "completed", "failure", runner_name="hosted-1",
                        steps=[{"name": "Set up job"}])]}, {}),
        })
        self.addCleanup(server.stop)
        by_status = {"queued": [run_records(10, "queued")], "in_progress": [run_records(11, "in_progress")],
                     "completed": [run_records(12, "completed")]}
        original = v.api_get_json

        def routing(token, path, params=None, **kw):
            if path.endswith("/actions/runs"):          # 列接口按 status 参数分发给不同的 run
                return by_status[params["status"]]
            return original(token, path, params, **kw)

        with mock.patch.object(v, "api_get_json", routing):
            fetched = v.fetch_state("t", "o/r", [SMOKE], v.parse_time(NOW), api_root=server.url)
        self.assertEqual([r["name"] for r in fetched["runners"]], [SMOKE])
        self.assertEqual(fetched["runners"][0]["labels"], ["self-hosted", "ci-smoke"])
        self.assertEqual([(j["name"], j["run_id"]) for j in fetched["queued_jobs"]], [("Queued", 10)])
        self.assertEqual([(j["name"], j["runner"]) for j in fetched["running_jobs"]], [("Running", SMOKE)])
        self.assertEqual([(j["name"], j["conclusion"], j["steps"]) for j in fetched["recent_jobs"]],
                         [("Done on smoke", "failure", ["Set up job", "Complete job"])])
        self.assertEqual(fetched["now"], NOW)

    def test_cli_real_mode_reads_the_api_and_exits_2_on_problems(self):
        def runners(status):
            return (200, {"total_count": 1, "runners": [
                {"name": SMOKE, "status": status, "busy": False, "labels": [{"name": "ci-smoke"}]}]}, {})

        server = FakeServer({
            "/repos/o/r/actions/runners": runners("offline"),
            # run 10 里只有一个排队 85 分钟、没有任何 runner 带全标签的 self-hosted job → 第二个问题
            "/repos/o/r/actions/runs": (200, {"total_count": 1, "runs": [run_records(10, "queued")]}, {}),
            "/repos/o/r/actions/runs/10/jobs": (200, {"total_count": 1, "jobs": [
                {"name": "Linux thing", "status": "queued", "conclusion": None, "runner_name": None,
                 "created_at": "2026-12-05T14:00:00Z", "labels": ["self-hosted", "nas"], "steps": []}]}, {}),
        })
        self.addCleanup(server.stop)
        out = os.path.join(self.temp.name, "out.txt")
        env = dict(os.environ, GITHUB_TOKEN="t", GITHUB_OUTPUT=out)
        env.pop("GITHUB_REPOSITORY", None)
        script = str(Path(v.__file__))
        command = [sys.executable, script, "--repo", "o/r", "--expect", SMOKE, "--api-root", server.url, "--now", NOW]
        run = subprocess.run(command, env=env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn(f"{SMOKE} 离线", run.stdout)
        written = Path(out).read_text()
        self.assertIn("ok=false\n", written)
        self.assertRegex(written, r"signature=[0-9a-f]{12}\n")
        self.assertIn("day=2026-12-05\n", written)
        # 两个问题 → $GITHUB_OUTPUT 的多行写法
        self.assertRegex(written, r"problems<<EOF_problems_\d+\nci-box-smoke 离线[^\n]*\n「Linux thing」排队 85 分钟[^\n]*\nEOF_problems_\d+\n")
        # 同一份假 API，runner 在线、没有排队 → 退出码 0、ok=true、problems 为空
        server.routes["/repos/o/r/actions/runners"] = runners("online")
        server.routes["/repos/o/r/actions/runs"] = (200, {"total_count": 0, "runs": []}, {})
        ok = subprocess.run(command, env=env, capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        appended = Path(out).read_text()[len(written):]        # $GITHUB_OUTPUT 是追加写
        self.assertIn("ok=true\n", appended)
        self.assertIn("problems=\n", appended)

    def test_cli_api_failure_exits_1(self):
        script = str(Path(v.__file__))
        env = dict(os.environ, GITHUB_TOKEN="t")
        env.pop("GITHUB_REPOSITORY", None)
        run = subprocess.run([sys.executable, script, "--repo", "o/r", "--api-root", "http://127.0.0.1:9"],
                             env=env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 1)
        self.assertIn("查 Actions API 失败", run.stdout)


class PushTests(unittest.TestCase):
    def setUp(self):
        self.server = FakeServer({"/key/": (200, {"code": 200}, {})})
        self.addCleanup(self.server.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.push_url = self.server.url + "/key/"

    def test_push_uses_the_release_notification_url_format(self):
        code = v.push(self.push_url, "标题", "正文内容", "https://example.invalid/runs/1")
        self.assertEqual(code, 200)
        request = self.server.requests[-1]
        self.assertEqual(urllib.parse.unquote(request["path"]),
                         "/key/标题/正文内容")
        query = urllib.parse.parse_qs(request["query"])
        self.assertEqual(query["url"], ["https://example.invalid/runs/1"])
        self.assertEqual(query["group"], ["QuiteNote CI"])
        self.assertEqual(query["icon"], [v.ICON_URL])
        self.assertEqual(request["headers"].get("User-Agent"), "QuiteNote-CI")

    def test_notify_without_push_url_prints_and_sends_nothing(self):
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            code = v.notify(v.assess(state("offline")), state("offline"), "")
        self.assertEqual(code, 0)
        self.assertEqual(self.server.requests, [])
        self.assertIn("[dry] 会推送给手机：Quite Note CI runner 接不了活", buffer.getvalue())

    def test_cli_notify_reads_the_saved_state_and_pushes(self):
        saved = os.path.join(self.temp.name, "state.json")
        Path(saved).write_text(json.dumps(state("offline"), ensure_ascii=False), encoding="utf-8")
        script = str(Path(v.__file__))
        env = dict(os.environ, GITHUB_REPOSITORY="o/r", GITHUB_RUN_ID="77", GITHUB_SERVER_URL="https://g.example")
        run = subprocess.run([sys.executable, script, "--notify", "--state-in", saved, "--push-url", self.push_url],
                             env=env, capture_output=True, text=True)
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        request = self.server.requests[-1]
        path = urllib.parse.unquote(request["path"])
        self.assertTrue(path.startswith("/key/Quite Note CI runner 接不了活/"), path)
        self.assertIn(f"{SMOKE} 离线", path)
        self.assertEqual(urllib.parse.parse_qs(request["query"])["url"], ["https://g.example/o/r/actions/runs/77"])

    def test_notify_survives_a_dead_push_endpoint(self):
        run = subprocess.run(
            [sys.executable, str(Path(v.__file__)), "--notify", "--state-in", self.saved_state(), "--push-url",
             "http://127.0.0.1:9/key/"], capture_output=True, text=True)
        self.assertEqual(run.returncode, 0)
        self.assertIn("手机推送异常", run.stdout)

    def saved_state(self):
        saved = os.path.join(self.temp.name, "state.json")
        Path(saved).write_text(json.dumps(state("offline"), ensure_ascii=False), encoding="utf-8")
        return saved

    def test_body_lists_every_problem_and_is_capped(self):
        s = state()
        s["queued_jobs"] += [job(f"Smoke {i}", ["self-hosted", "ci-smoke"], 100 + i, 60) for i in range(40)]
        title, body = v.compose(v.assess(s))
        self.assertEqual(title, v.PUSH_TITLE)
        self.assertLessEqual(len(body), v.PUSH_BODY_LIMIT)
        self.assertTrue(body.startswith("「Smoke 0」"))


if __name__ == "__main__":
    unittest.main()

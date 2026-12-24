#!/usr/bin/env python3
"""tools/validate_runner_health.py 的自测：内置样本 + 本地 HTTP 服务造假 API / 假推送端，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_runner_health.py' -v

不碰真实 Actions API，也不往手机推：推送断言看的是本地服务收到的请求。
假 API 只有 runs / jobs 两组接口（和 GITHUB_TOKEN 能读的范围一致），不给 runner 列表。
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
SCRIPT = str(Path(v.__file__))


def ago(minutes):
    return (v.parse_time(NOW) - v.dt.timedelta(minutes=minutes)).strftime(v.TIME_FORMAT)


def state(name="healthy"):
    """每个用例拿一份独立的样本（runner 名和真实机器不同）。"""
    return v.scenario_state(name, v.parse_time(NOW))


def job(name, labels, run_id, minutes_ago, status="queued", **extra):
    item = {"id": 1000 + run_id, "run_id": run_id, "workflow_name": "w", "name": name, "status": status,
            "conclusion": None, "created_at": ago(minutes_ago), "started_at": None, "completed_at": None,
            "runner_name": None, "labels": list(labels), "steps": []}
    item.update(extra)
    return item


def done(name, owner_label, run_id, minutes_ago, conclusion, step_names=("Set up job", "Complete job")):
    return job(name, ["self-hosted", owner_label], run_id, minutes_ago, status="completed", conclusion=conclusion,
               started_at=ago(minutes_ago - 1), completed_at=ago(minutes_ago - 2),
               steps=[{"name": n, "conclusion": "success", "started_at": None, "completed_at": None}
                      for n in step_names])


def codes(a_state, **thresholds):
    return sorted(p.code for p in v.assess(a_state, **thresholds).problems)


def problem(a_state, code):
    return next(p for p in v.assess(a_state).problems if p.code == code)


class RunnerConfigTests(unittest.TestCase):
    def test_name_and_label_pairs(self):
        self.assertEqual(v.parse_runners(["a=Lab-1", " b=two "]),
                         [{"name": "a", "label": "lab-1"}, {"name": "b", "label": "two"}])

    def test_malformed_pairs_are_rejected(self):
        for bad in ("a", "=x", "a=", ""):
            with self.assertRaises(ValueError, msg=bad):
                v.parse_runners([bad])

    def test_default_config_is_the_test_machine_only(self):
        # 2026-12-24 起只剩测试机上的冒烟 runner：开发机上的 macos-heavy-main 已删除，CI 改到 GitHub 托管 runner。
        # 默认清单和 runner-heartbeat.yml 里的 RUNNERS 必须一致（那边由 validate_runner_heartbeat_workflow.py 演）
        self.assertEqual(v.resolve_runners([]),
                         [{"name": "quitenote-ui-xyz", "label": "quitenote-ui"}])
        self.assertNotIn("macos-heavy", v.DEFAULT_RUNNERS, "开发机上的 runner 已经删了，别再盯它")

    def test_repeated_and_comma_separated_runner_args(self):
        self.assertEqual(v.resolve_runners(["a=one,two=2", " c=3 "]),
                         [{"name": "a", "label": "one"}, {"name": "two", "label": "2"}, {"name": "c", "label": "3"}])


class AssessTests(unittest.TestCase):
    def test_healthy_sample_has_no_problems(self):
        self.assertEqual(codes(state()), [])

    def test_each_scenario_raises_exactly_its_named_problem(self):
        self.assertEqual(codes(state("not-taking")), ["not-taking"])
        self.assertEqual(codes(state("hung")), ["hung"])
        self.assertEqual(codes(state("infra")), ["infra-fail"])
        self.assertEqual(codes(state("self-error")), ["self-error"])
        self.assertIn("心跳自己没跑成", problem(state("self-error"), "self-error").text)

    def test_drill_samples_carry_the_drill_flag(self):
        for name in ("healthy", "not-taking", "hung", "infra", "self-error"):
            self.assertTrue(state(name).get("drill"), name)

    def test_queue_behind_a_busy_runner_is_normal(self):
        s = state()
        s["jobs"].append(job("Build again", ["self-hosted", "ci-build"], 7, 300))
        self.assertEqual(codes(s), [])

    def test_job_waiting_on_a_running_sibling_is_not_stuck(self):
        # 等上游依赖的 job 在 API 里也是 queued、从 run 创建就开始计时（Tests 流水线的「App Store flavor」实测如此）；
        # 它的标签对着空闲的 ci-box-smoke，也不能报成「没人接」
        s = state()
        s["jobs"].append(job("App Store flavor", ["self-hosted", "ci-smoke"], 2, 45))
        self.assertEqual(codes(s), [])
        s["jobs"][-1]["run_id"] = 9                  # 换到一个没有 job 在跑的 run 里：就是没人接
        self.assertEqual(codes(s), ["not-taking"])

    def test_fresh_queue_is_fine_and_old_queue_on_an_idle_runner_is_not(self):
        s = state()
        s["jobs"].append(job("Local UI Smoke", ["self-hosted", "ci-smoke"], 5, 19))
        self.assertEqual(codes(s), [])
        s["jobs"][-1]["created_at"] = ago(21)
        self.assertEqual(codes(s), ["not-taking"])

    def test_one_alert_per_run(self):
        s = state()
        s["jobs"] += [job("Smoke a", ["self-hosted", "ci-smoke"], 5, 60),
                      job("Smoke b", ["self-hosted", "ci-smoke"], 5, 90)]
        self.assertEqual(codes(s), ["not-taking"])
        self.assertIn("90", problem(s, "not-taking").text)      # 报的是最早的那个

    def test_unassigned_self_hosted_jobs_are_ignored_but_counted(self):
        s = state()
        self.assertEqual(v.count_unassigned(s), 1)              # 样本里带 self-hosted + nas 的那个
        s["jobs"].append(job("Another NAS thing", ["self-hosted", "nas"], 6, 400))
        self.assertEqual(codes(s), [])
        self.assertEqual(v.count_unassigned(s), 2)
        # 不带 self-hosted 的不算进这一行
        s["jobs"].append(job("Unknown label", ["some-label"], 6, 400))
        self.assertEqual(v.count_unassigned(s), 2)

    def test_job_labels_identify_the_runner_not_just_self_hosted(self):
        # 坏样本：按「带 self-hosted」认亲的话，另一台正忙的 runner 也会被算进来 / 报到它头上
        s = state("not-taking")
        p = problem(s, "not-taking")
        self.assertIn(SMOKE, p.text)
        self.assertNotIn(BUILD, p.text)

    def test_label_match_ignores_case(self):
        s = state()
        s["jobs"].append(job("Local UI Smoke", ["self-hosted", "CI-Smoke"], 5, 60))
        self.assertEqual(codes(s), ["not-taking"])

    def test_queue_on_github_hosted_runners_is_none_of_our_business(self):
        s = state()
        s["jobs"].append(job("Release", ["macos-15"], 6, 400))
        self.assertEqual(codes(s), [])
        self.assertEqual(v.count_unassigned(s), 1)

    def test_hung_job_threshold_uses_started_at_and_scope(self):
        s = state()
        running = next(j for j in s["jobs"] if j["status"] == "in_progress")
        running["started_at"] = ago(89)
        self.assertEqual(codes(s), [])
        running["started_at"] = ago(91)
        self.assertEqual(codes(s), ["hung"])
        running["labels"] = ["self-hosted", "somewhere-else"]      # 不属于任何已配置的 runner：不算 hung
        self.assertNotIn("hung", codes(s))
        # started_at 缺失时退回 created_at
        running["labels"] = ["self-hosted", "ci-build"]
        running["started_at"], running["created_at"] = None, ago(100)
        self.assertEqual(codes(s), ["hung"])

    def test_infra_failures_must_be_consecutive_completed_jobs(self):
        def history(conclusions, step_names=("Set up job", "Complete job")):
            # 清单故意按从旧到新给：判定要按 completed_at 倒序取最新的几个
            return [done("Local UI Smoke", "ci-smoke", 10 + i, 300 - 60 * i, c, step_names)
                    for i, c in enumerate(conclusions)]

        s = state()
        s["jobs"] += history(["failure", "failure", "failure"])
        self.assertEqual(codes(s), ["infra-fail"])
        s = state()
        s["jobs"] += history(["failure", "failure"])
        self.assertEqual(codes(s), [])
        for middle in ("success", "cancelled", "skipped"):
            s = state()
            s["jobs"] += history(["failure", middle, "failure"])
            self.assertEqual(codes(s), [], middle)
        # 跑过业务步骤才红的 = 代码红，不是基础设施
        s = state()
        s["jobs"] += history(["failure", "failure", "failure"], ("Set up job", "Build", "Complete job"))
        self.assertEqual(codes(s), [])
        # 最新 3 个都是基础设施失败，更早是成功：仍要报
        s = state()
        s["jobs"] += history(["success", "failure", "failure", "failure"])
        self.assertEqual(codes(s), ["infra-fail"])
        # 没有 steps 的失败 job 也算没跑到业务步骤
        s = state()
        s["jobs"] += [dict(done("x", "ci-smoke", 10 + i, 300 - 60 * i, "failure"), steps=[]) for i in range(3)]
        self.assertEqual(codes(s), ["infra-fail"])
        # 还没跑完的 job 不算进「最近几个已跑完」
        s = state()
        s["jobs"] += history(["failure", "failure"]) + [job("x", ["self-hosted", "ci-smoke"], 13, 1, "in_progress")]
        self.assertEqual(codes(s), [])

    def test_infra_failures_on_other_runners_do_not_count(self):
        s = state("infra")
        for j in s["jobs"]:
            if j["status"] == "completed" and j["conclusion"] == "failure":
                j["labels"] = ["self-hosted", "nas"]
        self.assertEqual(codes(s), [])

    def test_self_error_state_is_a_problem(self):
        # 坏样本：查 API 失败后直接 exit 1 了事 → 看门狗自己哑了也没人知道；现在必须产出 self-error
        s = v.error_state("o/r", v.parse_runners(["a=lab"]), v.parse_time(NOW), "GET /x → HTTP 500")
        report = v.assess(s)
        self.assertEqual([(p.code, p.subject) for p in report.problems], [("self-error", "heartbeat")])
        self.assertIn("查 Actions API 失败：GET /x → HTTP 500", report.problems[0].text)
        self.assertFalse(report.ok)
        # 没有 error 字段就不报
        s.pop("error")
        self.assertEqual(codes(s), [])

    def test_signature_tracks_the_problem_set_not_the_wording(self):
        ok = v.assess(state())
        self.assertEqual(ok.problems, [])
        not_taking = v.assess(state("not-taking"))
        hung = v.assess(state("hung"))
        self.assertNotEqual(not_taking.signature, hung.signature)
        again = v.assess(state("not-taking"))
        again.problems[0].text = "换了一种说法"
        self.assertEqual(not_taking.signature, again.signature)
        both = v.assess(state())
        both.problems = not_taking.problems + hung.problems
        self.assertEqual(both.signature, v.Report(hung.problems + not_taking.problems).signature)


class FakeServer:
    """本地 HTTP 服务：按 path（或 (path, query) 精确匹配）给响应，可选 Link 头；收到的请求都记在 self.requests。"""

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
                owner.requests.append({"path": parsed.path, "query": parsed.query,
                                       "headers": dict(self.headers)})
                status, body, headers = route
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


def run_record(run_id, status):
    return {"id": run_id, "name": "w", "status": status, "html_url": f"https://example.invalid/runs/{run_id}"}


def api_job(name, status, labels, created="2026-12-05T15:00:00Z", conclusion=None, runner_name=None, steps=None,
            started_at=None, completed_at=None, job_id=1):
    return {"id": job_id, "name": name, "status": status, "conclusion": conclusion, "runner_name": runner_name,
            "created_at": created, "started_at": started_at, "completed_at": completed_at, "labels": labels,
            "steps": steps or [], "head_sha": "x", "check_run_url": "https://example.invalid/cr"}


def runs_by_status(by_status):
    """把 runs 列表接口按 status 参数分发（假服务的精确匹配键）。"""
    routes = {}
    for status, runs in by_status.items():
        for per_page in (50, 100, 15):
            routes[("/repos/o/r/actions/runs", f"status={status}&per_page={per_page}")] = (
                200, {"total_count": len(runs), "workflow_runs": runs}, {})
    return routes


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)

    def test_list_endpoints_follow_the_link_header_and_stop_at_max_pages(self):
        server = FakeServer({"/repos/o/r/actions/runs": (200, {"total_count": 2, "workflow_runs": [{"id": 1}]}, {})})
        self.addCleanup(server.stop)
        # 端口要等服务起来才知道：先起服务，再把带真实端口的 Link 头换进去
        page2 = "/repos/o/r/actions/runs?page=2"
        server.routes["/repos/o/r/actions/runs"] = (
            200, {"total_count": 2, "workflow_runs": [{"id": 1}]}, {"Link": f'<{server.url}{page2}>; rel="next"'})
        server.routes[("/repos/o/r/actions/runs", "page=2")] = (
            200, {"total_count": 2, "workflow_runs": [{"id": 2}, {"id": 3}]}, {"Link": f'<{server.url}/x>; rel="last"'})
        self.assertEqual(v.api_get_json("t", "/repos/o/r/actions/runs", api_root=server.url),
                         [{"id": 1}, {"id": 2}, {"id": 3}])
        self.assertEqual(len(server.requests), 2)
        self.assertEqual(server.requests[0]["headers"].get("Authorization"), "Bearer t")
        # 只给 1 页：拿到第一页就停，不跟着 Link 再问、也不报错（「最近 15 个跑完的」就是这样截断的）
        server.routes[("/repos/o/r/actions/runs", "page=2")] = (200, {"total_count": 2, "workflow_runs": [{"id": 9}]}, {})
        del server.requests[:]
        self.assertEqual(v.api_get_json("t", "/repos/o/r/actions/runs", api_root=server.url, max_pages=1), [{"id": 1}])
        self.assertEqual(len(server.requests), 1)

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
            v.api_get_json("t", "/repos/o/r/actions/runs", api_root="http://127.0.0.1:9")

    def test_fetch_state_reads_only_runs_and_jobs(self):
        created = "2026-12-05T15:10:00Z"
        routes = runs_by_status({
            "in_progress": [run_record(11, "in_progress")], "queued": [run_record(10, "queued")],
            "completed": [run_record(12, "completed"), run_record(13, "completed")]})
        routes.update({
            "/repos/o/r/actions/runs/10/jobs": (200, {"total_count": 2, "jobs": [
                api_job("Queued", "queued", ["self-hosted", "ci-smoke"], job_id=1),
                api_job("Pending", "pending", ["self-hosted", "ci-smoke"], job_id=2)]}, {}),
            "/repos/o/r/actions/runs/11/jobs": (200, {"total_count": 1, "jobs": [
                api_job("Running", "in_progress", ["self-hosted", "ci-build"], created, runner_name="ci-box-build",
                        started_at=created, job_id=3)]}, {}),
            "/repos/o/r/actions/runs/12/jobs": (200, {"total_count": 2, "jobs": [
                api_job("Done on smoke", "completed", ["self-hosted", "ci-smoke"], created, "failure", SMOKE,
                        steps=[{"name": "Set up job", "conclusion": "success", "started_at": "a", "completed_at": "b",
                                "number": 1}, {"name": "Complete job", "conclusion": "failure"}], job_id=4),
                api_job("Done elsewhere", "completed", ["ubuntu-latest"], created, "failure", "hosted-1",
                        steps=[{"name": "Set up job"}], job_id=5)]}, {}),
            "/repos/o/r/actions/runs/13/jobs": (200, {"total_count": 0, "jobs": []}, {}),
        })
        server = FakeServer(routes)
        self.addCleanup(server.stop)
        runners = v.parse_runners([f"{SMOKE}=ci-smoke"])
        fetched = v.fetch_state("t", "o/r", runners, v.parse_time(NOW), api_root=server.url)

        asked = sorted(r["path"] + "?" + r["query"] for r in server.requests)
        self.assertEqual(asked, sorted([
            "/repos/o/r/actions/runs?status=in_progress&per_page=100",
            "/repos/o/r/actions/runs/11/jobs?filter=latest&per_page=100",
            "/repos/o/r/actions/runs?status=queued&per_page=100",
            "/repos/o/r/actions/runs/10/jobs?filter=latest&per_page=100",
            "/repos/o/r/actions/runs?status=completed&per_page=15",
            "/repos/o/r/actions/runs/12/jobs?filter=latest&per_page=100",
            "/repos/o/r/actions/runs/13/jobs?filter=latest&per_page=100"]))
        self.assertEqual(fetched["repo"], "o/r")
        self.assertEqual(fetched["now"], NOW)
        self.assertEqual(fetched["runners"], runners)
        self.assertNotIn("error", fetched)
        by_name = {j["name"]: j for j in fetched["jobs"]}
        # pending（等上游依赖）的 job 原样留着，判定不看它
        self.assertEqual(sorted(by_name), ["Done elsewhere", "Done on smoke", "Pending", "Queued", "Running"])
        self.assertEqual(by_name["Queued"]["run_id"], 10)
        self.assertEqual(by_name["Running"]["runner_name"], "ci-box-build")
        self.assertEqual(by_name["Done on smoke"]["conclusion"], "failure")
        # job 只留用得到的字段：steps 只剩 name / conclusion / 两个时间
        self.assertEqual(sorted(by_name["Done on smoke"]["steps"][0]), ["completed_at", "conclusion", "name", "started_at"])
        self.assertEqual(sorted(by_name["Queued"]), sorted(v.JOB_FIELDS + ("steps",)))
        # 形状能直接喂给 assess
        self.assertEqual(sorted(p.code for p in v.assess(fetched).problems), ["not-taking"])

    def test_runs_listed_under_two_statuses_are_fetched_once(self):
        # run 在查询途中从 queued 变 in_progress 的话会在两个列表里都出现：job 不能重复
        routes = runs_by_status({"in_progress": [run_record(10, "in_progress")], "queued": [run_record(10, "queued")],
                                 "completed": []})
        routes["/repos/o/r/actions/runs/10/jobs"] = (200, {"total_count": 1, "jobs": [
            api_job("Running", "in_progress", ["self-hosted", "ci-smoke"])]}, {})
        server = FakeServer(routes)
        self.addCleanup(server.stop)
        fetched = v.fetch_state("t", "o/r", v.parse_runners([f"{SMOKE}=ci-smoke"]), v.parse_time(NOW), api_root=server.url)
        self.assertEqual(len(fetched["jobs"]), 1)
        self.assertEqual(len([r for r in server.requests if r["path"].endswith("/jobs")]), 1)

    def run_cli(self, env=None, *extra, api_root=None):
        out = os.path.join(self.temp.name, "out.txt")
        environment = {k: x for k, x in os.environ.items() if k not in ("GITHUB_TOKEN", "GITHUB_REPOSITORY")}
        environment.update(GITHUB_OUTPUT=out)
        environment.update(env or {})
        run = subprocess.run([sys.executable, SCRIPT, "--repo", "o/r", "--runner", f"{SMOKE}=ci-smoke",
                              "--api-root", api_root or self.server.url, "--now", NOW, *extra],
                             env=environment, capture_output=True, text=True)
        return run, out

    def failing_api(self):
        # run 10 里只有一个排队 85 分钟、ci-box-smoke 闲着的 job
        routes = runs_by_status({"in_progress": [], "queued": [run_record(10, "queued")], "completed": []})
        routes["/repos/o/r/actions/runs/10/jobs"] = (200, {"total_count": 1, "jobs": [
            api_job("Local UI Smoke", "queued", ["self-hosted", "ci-smoke"], created=ago(85))]}, {})
        return routes

    def test_cli_real_mode_reads_the_api_and_exits_2_on_problems(self):
        self.server = FakeServer(self.failing_api())
        self.addCleanup(self.server.stop)
        run, out = self.run_cli({"GITHUB_TOKEN": "t"})
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn(f"「Local UI Smoke」排队 85 分钟，{SMOKE}", run.stdout)
        written = Path(out).read_text()
        self.assertIn("ok=false\n", written)
        self.assertRegex(written, r"signature=[0-9a-f]{12}\n")
        self.assertIn("day=2026-12-05\n", written)
        self.assertIn("problems=「Local UI Smoke」排队 85 分钟", written)
        # 同一个 job 换到别的标签：自托管但不属于已配置的 runner → 数一行、不是问题
        self.server.routes["/repos/o/r/actions/runs/10/jobs"] = (200, {"total_count": 2, "jobs": [
            api_job("Linux thing", "queued", ["self-hosted", "nas"], created=ago(400)),
            api_job("Release", "queued", ["ubuntu-latest"], created=ago(400))]}, {})
        run, out = self.run_cli({"GITHUB_TOKEN": "t"})
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        self.assertIn("有 1 个自托管 job 的标签不属于任何已配置的 runner", run.stdout)
        self.assertNotIn("::error", run.stdout)
        self.assertIn("ok=true\n", Path(out).read_text())

    def test_cli_exits_2_with_self_error_when_the_api_fails(self):
        self.server = FakeServer({"/repos/o/r/actions/runs": (500, {"message": "nope"}, {})})
        self.addCleanup(self.server.stop)
        run, out = self.run_cli({"GITHUB_TOKEN": "t"})
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn("::error title=self-error::心跳自己没跑成：查 Actions API 失败：", run.stdout)
        self.assertIn("HTTP 500", run.stdout)
        written = Path(out).read_text()
        self.assertIn("ok=false\n", written)
        self.assertRegex(written, r"problems=心跳自己没跑成：[^\n]*HTTP 500\n")
        # 连不上（runner 的网断了）也一样
        run = subprocess.run(
            [sys.executable, SCRIPT, "--repo", "o/r", "--runner", f"{SMOKE}=ci-smoke", "--api-root",
             "http://127.0.0.1:9", "--now", NOW],
            env=dict(os.environ, GITHUB_TOKEN="t"), capture_output=True, text=True)
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertIn("::error title=self-error::", run.stdout)

    def test_cli_without_token_is_a_usage_error(self):
        # GITHUB_TOKEN 不是 run: 步骤的默认环境变量（run 47545787642 实测）：没传就是用法错误，退出码 1
        run, out = self.run_cli(api_root="http://127.0.0.1:9")
        self.assertEqual(run.returncode, 1, run.stdout + run.stderr)
        self.assertIn("没有 GITHUB_TOKEN", run.stderr)
        self.assertFalse(Path(out).exists(), "用法错误不该往 $GITHUB_OUTPUT 写任何东西")
        run = subprocess.run([sys.executable, SCRIPT, "--bogus"], capture_output=True, text=True)
        self.assertEqual(run.returncode, 1)
        run = subprocess.run([sys.executable, SCRIPT, "--runner", "no-label-here"], capture_output=True, text=True)
        self.assertEqual(run.returncode, 1)
        self.assertIn("名字=标签", run.stderr)

    def test_drill_mode_writes_a_drill_prefixed_signature_and_never_touches_the_api(self):
        self.server = FakeServer({})
        self.addCleanup(self.server.stop)
        run, out = self.run_cli({"QN_HEALTH_API_ROOT": self.server.url}, "--scenario", "not-taking")
        self.assertEqual(run.returncode, 2, run.stdout + run.stderr)
        self.assertEqual(self.server.requests, [])
        written = Path(out).read_text()
        self.assertRegex(written, r"signature=drill-[0-9a-f]{12}\n")
        self.assertIn("ok=false\n", written)


class PushTests(unittest.TestCase):
    def setUp(self):
        self.server = FakeServer({"/key/": (200, {"code": 200}, {})})
        self.addCleanup(self.server.stop)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.push_url = self.server.url + "/key/"

    def saved_state(self, name="not-taking"):
        saved = os.path.join(self.temp.name, "state.json")
        Path(saved).write_text(json.dumps(state(name), ensure_ascii=False), encoding="utf-8")
        return saved

    def test_push_uses_the_release_notification_url_format(self):
        code = v.push(self.push_url, "标题", "正文内容", "https://example.invalid/runs/1")
        self.assertEqual(code, 200)
        request = self.server.requests[-1]
        self.assertEqual(urllib.parse.unquote(request["path"]), "/key/标题/正文内容")
        query = urllib.parse.parse_qs(request["query"])
        self.assertEqual(query["url"], ["https://example.invalid/runs/1"])
        self.assertEqual(query["group"], ["QuiteNote CI"])
        self.assertEqual(query["icon"], [v.ICON_URL])
        self.assertEqual(request["headers"].get("User-Agent"), "QuiteNote-CI")

    def test_notify_without_push_url_prints_and_sends_nothing(self):
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            code = v.notify(v.assess(state("not-taking")), state("not-taking"), "")
        self.assertEqual(code, 0)
        self.assertEqual(self.server.requests, [])
        self.assertIn("[dry] 会推送给手机：Quite Note CI runner 接不了活", buffer.getvalue())

    def test_cli_notify_reads_the_saved_state_and_pushes(self):
        env = dict(os.environ, GITHUB_REPOSITORY="o/r", GITHUB_RUN_ID="77", GITHUB_SERVER_URL="https://g.example")
        env.pop("GITHUB_TOKEN", None)
        for name, expected in (("not-taking", f"{SMOKE} 上没有在跑的 job"),
                               ("self-error", "心跳自己没跑成：查 Actions API 失败")):
            run = subprocess.run([sys.executable, SCRIPT, "--notify", "--state-in", self.saved_state(name),
                                  "--push-url", self.push_url], env=env, capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            request = self.server.requests[-1]
            path = urllib.parse.unquote(request["path"])
            self.assertTrue(path.startswith("/key/Quite Note CI runner 接不了活/"), path)
            self.assertIn(expected, path)
        self.assertEqual(urllib.parse.parse_qs(request["query"])["url"], ["https://g.example/o/r/actions/runs/77"])

    def test_notify_returns_3_when_the_push_endpoint_fails(self):
        # 退出码 3 = 没推出去：workflow 靠它决定不记「今天提醒过了」
        self.server.routes["/key/"] = (500, {"message": "boom"}, {})
        run = subprocess.run([sys.executable, SCRIPT, "--notify", "--state-in", self.saved_state(), "--push-url",
                              self.push_url], capture_output=True, text=True)
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("::warning::手机推送失败: HTTP Error 500", run.stdout)
        run = subprocess.run([sys.executable, SCRIPT, "--notify", "--state-in", self.saved_state(), "--push-url",
                              "http://127.0.0.1:9/key/"], capture_output=True, text=True)
        self.assertEqual(run.returncode, 3, run.stdout + run.stderr)
        self.assertIn("::warning::手机推送失败", run.stdout)

    def test_body_lists_every_problem_and_is_capped(self):
        s = state()
        s["jobs"] += [job(f"Smoke {i}", ["self-hosted", "ci-smoke"], 100 + i, 60) for i in range(40)]
        title, body = v.compose(v.assess(s))
        self.assertEqual(title, v.PUSH_TITLE)
        self.assertLessEqual(len(body), v.PUSH_BODY_LIMIT)
        self.assertTrue(body.startswith("「Smoke 0」"))


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""runner-heartbeat.yml 的本地自检：解析它，并把每一段 run 原样在本地「演」一遍（对应 AGENTS「改 workflow 推送前的两道本地验证」）。

    python3 tools/validate_runner_heartbeat_workflow.py        # 需要 PyYAML；全程不联网、不碰 GitHub、不推手机

做什么：
  1. 整份 workflow 用 yaml.safe_load 能解析，静态断言：只有 schedule / workflow_dispatch 两种触发、
     权限只有 actions:read + contents:read、跑在托管 runner 上、用到的 action 都在白名单里、
     去重的 cache 步骤 restore 带 lookup-only 且 key 和 save 的一致、check 步骤把 GITHUB_TOKEN 传进了 env、
     记标记的步骤排在推送步骤之后；
  2. 把 job 里的步骤按顺序在本地执行：run 段原文交给 `bash --noprofile --norc -eo pipefail`（GitHub 的默认 shell），
     `${{ … }}` 表达式用一个只认本 workflow 用到的语法子集的小求值器算，cache / checkout 步骤用桩替身；
     Actions API 和推送端都是本地假服务。
     演的几幕（SCENES）：定时·健康 / 定时·接不了活（第一次）/ 同一天第二次（命中去重）/ 定时·推送失败 /
     没配 PHONE_PUSH_URL / 定时·API 500（self-error）/ 手动 real+push / 手动 real 不勾 push /
     演练样本 not-taking / 演练样本 healthy。
     断言每一步该不该跑、推送端收到了几条、job 最后红不红、有没有存「今天提醒过了」的标记、摘要和日志里有什么。

模拟器不许替 workflow 补环境（2026-12-06 的教训）：第一版 simulate() 偷偷往环境里塞了 GITHUB_TOKEN、
假 API 又总给 runner 列表，把「真实运行时脚本以用法错误退出、接口 403」两个 bug 全盖住了——心跳是死的且是绿的。
现在 run 步骤的环境只有三个来源：这一步自己声明的 env:（经 ctx 渲染）、GitHub runner 真实会给的默认变量
（DEFAULT_ENV）、测试钩子 QN_HEALTH_API_ROOT。workflow 忘了传 GITHUB_TOKEN，这里就会像真实环境一样失败。

改过这个 workflow 或 tools/validate_runner_health.py 之后推送前跑一遍；
坏样本（把条件改坏后必须报错）在 tools/test_validate_runner_heartbeat_workflow.py。
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import yaml

REPO = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
WORKFLOW = os.path.join(REPO, ".github/workflows/runner-heartbeat.yml")
SCRIPT = os.path.join(REPO, "tools/validate_runner_health.py")
ALLOWED_USES = {"actions/checkout@v4", "actions/cache/restore@v4", "actions/cache/save@v4"}
ALLOWED_TRIGGERS = {"schedule", "workflow_dispatch"}
# GitHub runner 真实会给 run: 步骤的默认变量：官方文档「Default environment variables」那张表（2026-12-06 抄），
# 加上 HOME / PATH。模拟器只许从这里补环境；GITHUB_TOKEN 故意不在里面。
# 这张表本身也会错：PR #57 的摘要步骤把 GITHUB_STEP_SUMMARY 写成了 GITHUB_SUMMARY，而当时这里的表凭空列了
# GITHUB_SUMMARY——本地 10 幕全绿，合并后第一次真实演练摘要步骤就红了（run 47558078331）。
# 所以表必须是文档里的真名字，且 run: 段引用的每个默认变量都要在表里或在本步骤的 env: 里（static_problems）
DEFAULT_ENV = ("CI", "GITHUB_ACTION", "GITHUB_ACTION_PATH", "GITHUB_ACTION_REPOSITORY", "GITHUB_ACTIONS", "GITHUB_ACTOR",
               "GITHUB_API_URL", "GITHUB_BASE_REF", "GITHUB_ENV", "GITHUB_EVENT_NAME", "GITHUB_EVENT_PATH",
               "GITHUB_GRAPHQL_URL", "GITHUB_HEAD_REF", "GITHUB_JOB", "GITHUB_OUTPUT", "GITHUB_PATH", "GITHUB_REF",
               "GITHUB_REF_NAME", "GITHUB_REF_PROTECTED", "GITHUB_REF_TYPE", "GITHUB_REPOSITORY", "GITHUB_REPOSITORY_OWNER",
               "GITHUB_RETENTION_DAYS", "GITHUB_RUN_ATTEMPT", "GITHUB_RUN_ID", "GITHUB_RUN_NUMBER", "GITHUB_SERVER_URL",
               "GITHUB_SHA", "GITHUB_STEP_SUMMARY", "GITHUB_TRIGGERING_ACTOR", "GITHUB_WORKFLOW", "GITHUB_WORKFLOW_REF",
               "GITHUB_WORKFLOW_SHA", "RUNNER_DEBUG", "RUNNER_NAME", "RUNNER_OS", "RUNNER_TEMP", "RUNNER_TOOL_CACHE",
               "RUNNER_WORKSPACE", "HOME", "PATH")
# run: 段里引用默认变量的写法：$GITHUB_X / ${GITHUB_X} / $RUNNER_X / $CI
DEFAULT_VAR_RE = re.compile(r"\$\{?(GITHUB_[A-Z0-9_]+|RUNNER_[A-Z0-9_]+|CI)\}?")


def referenced_default_vars(step):
    """这个步骤的 run: 段引用了哪些默认变量（名字写错的那个也会被列出来，交给 static_problems 判）。"""
    return set(DEFAULT_VAR_RE.findall(step.get("run") or ""))
JOB = "heartbeat"
PUSH_TITLE = "Quite Note CI runner 接不了活"


# ---------------------------------------------------------------------------
# ${{ }} 表达式：只认本 workflow 用到的语法子集
# ---------------------------------------------------------------------------
TOKEN = re.compile(r"\s*(==|!=|&&|\|\||!|\(|\)|'[^']*'|[A-Za-z_][A-Za-z0-9_.\-]*|-?\d+(?:\.\d+)?)")


def tokenize(text):
    tokens, pos = [], 0
    while text[pos:].strip():
        match = TOKEN.match(text, pos)
        if not match:
            raise ValueError(f"表达式看不懂：{text[pos:]!r}（在 {text!r} 里）")
        tokens.append(match.group(1))
        pos = match.end()
    return tokens


def parse(tokens):
    """递归下降：or → and → equality → unary → primary。返回嵌套元组。"""
    index = [0]

    def peek():
        return tokens[index[0]] if index[0] < len(tokens) else None

    def take():
        token = peek()
        index[0] += 1
        return token

    def or_expr():
        node = and_expr()
        while peek() == "||":
            take()
            node = ("||", node, and_expr())
        return node

    def and_expr():
        node = equality()
        while peek() == "&&":
            take()
            node = ("&&", node, equality())
        return node

    def equality():
        node = unary()
        while peek() in ("==", "!="):
            node = (take(), node, unary())
        return node

    def unary():
        if peek() == "!":
            take()
            return ("!", unary())
        return primary()

    def primary():
        token = take()
        if token == "(":
            node = or_expr()
            if take() != ")":
                raise ValueError("括号不配对")
            return node
        if token is None:
            raise ValueError("表达式提前结束")
        if token.startswith("'"):
            return ("lit", token[1:-1])
        if re.fullmatch(r"-?\d+(?:\.\d+)?", token):
            return ("lit", float(token) if "." in token else int(token))
        if peek() == "(":
            take()
            if take() != ")":
                raise ValueError(f"不认识带参数的函数：{token}")
            if token not in ("always", "success", "failure"):
                raise ValueError(f"不认识的函数：{token}")
            return ("call", token)
        if token in ("true", "false", "null"):
            return ("lit", {"true": True, "false": False, "null": None}[token])
        return ("ref", token)

    node = or_expr()
    if peek() is not None:
        raise ValueError(f"表达式后面还有东西：{tokens[index[0]:]}")
    return node


def lookup(path, ctx):
    value = ctx
    for part in path.split("."):
        if not isinstance(value, dict) or part not in value:
            return None
        value = value[part]
    return value


def truthy(value):
    return value not in (None, False, 0, "")


def rank(value):
    """GitHub 的比较规则：两边按更高的类型统一后再比（空 < 布尔 < 数字 < 字符串）。"""
    if value is None:
        return 0
    if isinstance(value, bool):
        return 1
    if isinstance(value, (int, float)):
        return 2
    return 3


def coerce(value, kind):
    if kind == 0:
        return None
    if kind == 1:
        return truthy(value)
    if kind == 2:
        try:
            return float(value)
        except (TypeError, ValueError):
            return 1.0 if truthy(value) else 0.0
    if value is None:
        return ""
    if isinstance(value, bool):
        return "true" if value else "false"
    return str(value)


def evaluate(node, ctx):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "ref":
        return lookup(node[1], ctx)
    if kind == "call":
        return {"always": True, "success": True, "failure": False}[node[1]]
    if kind == "!":
        return not truthy(evaluate(node[1], ctx))
    if kind == "&&":
        left = evaluate(node[1], ctx)
        return evaluate(node[2], ctx) if truthy(left) else left
    if kind == "||":
        left = evaluate(node[1], ctx)
        return left if truthy(left) else evaluate(node[2], ctx)
    left, right = evaluate(node[1], ctx), evaluate(node[2], ctx)
    top = max(rank(left), rank(right))
    left, right = coerce(left, top), coerce(right, top)
    if top == 3:
        left, right = left.lower(), right.lower()
    return (left == right) if kind == "==" else (left != right)


def render(text, ctx):
    def replace(match):
        value = evaluate(parse(tokenize(match.group(1))), ctx)
        if value is None:
            return ""
        if isinstance(value, bool):
            return "true" if value else "false"
        return str(value)
    return re.sub(r"\$\{\{(.*?)\}\}", replace, str(text))


# ---------------------------------------------------------------------------
# 本地假服务：Actions API + 推送端
# ---------------------------------------------------------------------------
class FakeServer:
    """本地 HTTP 服务。路由的键是 path（以 ^ 开头的键按正则匹配）；值是 (status, body, headers)，
    或者一个 (path, query字典) → 它的函数。
    推送地址的路径里带着标题正文：按最长前缀找。收到的请求都记在 self.requests。"""

    def __init__(self, routes):
        self.routes, self.requests = dict(routes), []
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                parsed = urllib.parse.urlsplit(self.path)
                route = owner.routes.get(parsed.path)
                if route is None:                   # 以 ^ 开头的键是正则（jobs 的路径里带 run id）
                    route = next((v for k, v in owner.routes.items()
                                  if k.startswith("^") and re.fullmatch(k, parsed.path)), None)
                if route is None:                   # 推送地址的路径里带着标题正文：按前缀找
                    prefixes = [k for k in owner.routes if parsed.path.startswith(k)]
                    route = owner.routes[max(prefixes, key=len)] if prefixes else (404, {"message": "no route"}, {})
                query = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query).items()}
                owner.requests.append({"path": parsed.path, "query": parsed.query})
                status, body, headers = route(parsed.path, query) if callable(route) else route
                payload = json.dumps(body).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                for key, value in (headers or {}).items():
                    self.send_header(key, value)
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.server.shutdown()
        self.server.server_close()


def _api_sample(now, kind):
    """假 Actions API 的样本：只有 runs / jobs 两组接口，用真实的响应形状。时间都相对 now（脚本不传 --now）。"""
    import datetime as dt

    def ago(minutes):
        return (now - dt.timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%SZ")

    def job(job_id, name, status, labels, created, *, started=None, completed=None, conclusion=None,
            steps=(), runner_name=None):
        full = [{"name": "Set up job", "conclusion": "success", "started_at": started, "completed_at": started}]
        full += [{"name": s, "conclusion": "success", "started_at": started, "completed_at": started} for s in steps]
        full += [{"name": "Complete job", "conclusion": "success", "started_at": completed, "completed_at": completed}]
        return {"id": job_id, "run_id": 0, "workflow_name": "w", "name": name, "status": status,
                "conclusion": conclusion, "created_at": created, "started_at": started, "completed_at": completed,
                "runner_name": runner_name, "labels": list(labels), "steps": full}

    runs = {                                   # id → (status, jobs)
        2: ("in_progress", [job(12, "Unit tests", "in_progress", ["self-hosted", "macos-heavy"], ago(13),
                                 started=ago(12), steps=("Build",), runner_name="macos-heavy-main")]),
        1: ("queued", [job(11, "Build", "queued", ["self-hosted", "macos-heavy"], ago(45))]),
        3: ("completed", [job(13, "Build", "completed", ["self-hosted", "macos-heavy"], ago(600), started=ago(599),
                               completed=ago(540), conclusion="success", steps=("Build",),
                               runner_name="macos-heavy-main"),
                          job(14, "Release", "completed", ["ubuntu-latest"], ago(600), started=ago(599),
                               completed=ago(580), conclusion="success", steps=("Build",), runner_name="runner-abc")]),
        4: ("queued", [job(15, "Linux thing", "queued", ["self-hosted", "nas"], ago(300))]),
    }
    if kind == "not-taking":                   # run 5 里没有在跑的 job，quitenote-ui-xyz 闲着——没人接
        runs[5] = ("queued", [job(51, "Local UI Smoke", "queued", ["self-hosted", "quitenote-ui"], ago(50))])
    elif kind == "api_error":
        return {"/repos/o/r/actions/runs": lambda path, query: (500, {"message": "nope"}, {})}

    def runs_route(path, query):
        wanted = [run_id for run_id, (status, _) in runs.items() if status == query.get("status")]
        wanted.sort(reverse=True)
        items = [{"id": run_id, "name": "w", "status": runs[run_id][0],
                  "html_url": f"https://example.invalid/runs/{run_id}"} for run_id in wanted[:15]]
        return 200, {"total_count": len(items), "workflow_runs": items}, {}

    def jobs_route(path, query):
        run_id = int(path.rstrip("/").split("/")[-2])
        jobs = [dict(j, run_id=run_id) for j in runs.get(run_id, (None, []))[1]]
        return 200, {"total_count": len(jobs), "jobs": jobs}, {}

    return {"/repos/o/r/actions/runs": runs_route, "^/repos/o/r/actions/runs/\\d+/jobs": jobs_route}


def api_server(kind):
    import datetime as dt
    return FakeServer(_api_sample(dt.datetime.now(dt.timezone.utc), kind))


# ---------------------------------------------------------------------------
# 把 job 演一遍
# ---------------------------------------------------------------------------
def parse_outputs(path):
    """读 $GITHUB_OUTPUT：`key=value` 或 `key<<EOF … EOF`。"""
    outputs, lines, index = {}, [], 0
    if os.path.exists(path):
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    while index < len(lines):
        line = lines[index]
        index += 1
        if "<<" in line:
            key, delimiter = line.split("<<", 1)
            body = []
            while index < len(lines) and lines[index] != delimiter:
                body.append(lines[index])
                index += 1
            outputs[key] = "\n".join(body)
            index += 1
        elif "=" in line:
            key, value = line.split("=", 1)
            outputs[key] = value
    return outputs


def simulate(doc, *, event, inputs, cache, api, push, push_url=None):
    """跑一遍 job。cache 是跨幕共享的集合（已提醒过的 key）；push 是共用的假推送端。"""
    push_url = push.url + "/key/" if push_url is None else push_url
    work = tempfile.mkdtemp(prefix="qn-heartbeat-")
    try:
        os.makedirs(os.path.join(work, "tools"))
        shutil.copy(SCRIPT, os.path.join(work, "tools", "validate_runner_health.py"))
        output_file, summary_file = os.path.join(work, "out.txt"), os.path.join(work, "summary.md")
        open(output_file, "w").close()
        ctx = {"github": {"event_name": event, "run_id": "4242", "repository": "o/r"},
               "inputs": inputs, "secrets": {"PHONE_PUSH_URL": push_url, "GITHUB_TOKEN": "fake-token"}, "steps": {}}
        result = {"ran": [], "pushes_before": len(push.requests), "failed_at": None, "cache_saved": [],
                  "dedup_key": None, "dedup_hit": None, "logs": {}}
        for index, step in enumerate(doc["jobs"][JOB]["steps"]):
            step_id = step.get("id") or f"step{index}"
            if "if" in step and not truthy(evaluate(parse(tokenize(step["if"])), ctx)):
                ctx["steps"][step_id] = {"outcome": "skipped", "outputs": {}}   # 和 GitHub 一样：跳过的步骤 outcome=skipped
                continue
            result["ran"].append(step_id)
            if "uses" in step:                      # 桩：checkout 什么都不做；cache 查 / 存那个共享集合
                if step["uses"] == "actions/cache/restore@v4":
                    result["dedup_key"] = render(step["with"]["key"], ctx)
                    result["dedup_hit"] = result["dedup_key"] in cache
                elif step["uses"] == "actions/cache/save@v4":
                    key = render(step["with"]["key"], ctx)
                    if key not in cache:
                        cache.add(key)
                        result["cache_saved"].append(key)
            else:
                env = {k: v for k, v in os.environ.items() if k in DEFAULT_ENV}
                env.update({render(k, ctx): render(v, ctx) for k, v in (step.get("env") or {}).items()})
                env.update(HOME=work, GITHUB_OUTPUT=output_file, GITHUB_STEP_SUMMARY=summary_file,
                           GITHUB_EVENT_NAME=event, GITHUB_RUN_ID="4242", GITHUB_REPOSITORY="o/r",
                           GITHUB_SERVER_URL="https://github.com", RUNNER_TEMP=os.path.join(work, "tmp"))
                env["QN_HEALTH_API_ROOT"] = api.url      # 测试钩子：让脚本连本地假 API
                process = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", render(step["run"], ctx)],
                    cwd=work, env=env, capture_output=True, text=True)
                result["logs"][step_id] = process.stdout + process.stderr
                if process.returncode != 0 and not step.get("continue-on-error"):
                    result["failed_at"] = step_id
                    break
            outcome = "success"
            if "run" in step:
                outcome = "success" if process.returncode == 0 else "failure"
            outputs = parse_outputs(output_file) if "run" in step else {}
            if step.get("uses") == "actions/cache/restore@v4":
                outputs["cache-hit"] = "true" if result["dedup_hit"] else "false"
            ctx["steps"][step_id] = {"outcome": outcome, "outputs": outputs}
        result["pushes"] = len(push.requests) - result["pushes_before"]
        if os.path.exists(summary_file):
            with open(summary_file, encoding="utf-8") as fh:
                result["summary"] = fh.read()
        else:
            result["summary"] = ""
        result["outputs"] = ctx["steps"].get("check", {}).get("outputs", {})
        return result
    finally:
        shutil.rmtree(work, ignore_errors=True)


def static_problems(doc):
    problems = []
    triggers = set(doc.get(True) or doc.get("on") or {})
    if not triggers <= ALLOWED_TRIGGERS or "schedule" not in triggers:
        problems.append(f"触发方式只能是 {sorted(ALLOWED_TRIGGERS)}，现在是 {sorted(triggers)}")
    permissions = doc.get("permissions") or {}
    if permissions != {"actions": "read", "contents": "read"}:
        problems.append(f"权限应该是 actions:read + contents:read，现在是 {permissions}")
    job = doc["jobs"][JOB]
    if "self-hosted" in json.dumps(job.get("runs-on")):
        problems.append("心跳不能跑在自托管 runner 上（它坏了心跳也跟着哑）")
    if "concurrency" not in doc:
        problems.append("缺 concurrency（两轮同时跑会各推一条）")
    restore = save = None
    order = {}
    for index, step in enumerate(job["steps"]):
        order[step.get("id")] = index
        if "uses" in step and step["uses"] not in ALLOWED_USES:
            problems.append(f"用到的 action 不在白名单里：{step['uses']}")
        if step.get("uses") == "actions/cache/restore@v4":
            restore = step
            if str((step.get("with") or {}).get("lookup-only")).lower() != "true":
                problems.append("去重的 cache restore 必须带 lookup-only: true（只查不下载）")
        if step.get("uses") == "actions/cache/save@v4":
            save = step
    if restore is None or save is None:
        problems.append("缺去重的 cache restore / save 步骤")
    elif restore["with"]["key"] != save["with"]["key"]:
        problems.append(f"restore 和 save 的 key 不一样：{restore['with']['key']} ≠ {save['with']['key']}")
    # GITHUB_TOKEN 不是 run: 步骤的默认环境变量（run 47545787642 实测）：check 步骤必须显式传
    check = next((x for x in job["steps"] if x.get("id") == "check"), {})
    if "${{ secrets.GITHUB_TOKEN }}" not in str((check.get("env") or {}).get("GITHUB_TOKEN", "")):
        problems.append("check 步骤必须用 env 把 secrets.GITHUB_TOKEN 传进去（run: 步骤的默认环境里没有它，"
                        "脚本会以用法错误退出、心跳是死的且是绿的）")
    # run: 段引用的默认变量必须真的存在：名字写错（GITHUB_SUMMARY ≠ GITHUB_STEP_SUMMARY）在真实环境里是空串，
    # 重定向到空文件名直接让步骤失败——PR #57 合并后的第一次演练就是这么红的
    for step in job["steps"]:
        declared = set(step.get("env") or {})
        for name in sorted(referenced_default_vars(step) - declared):
            if name not in DEFAULT_ENV:
                problems.append(f"步骤「{step.get('name') or step.get('id')}」用了 ${name}：它不是 GitHub runner 的默认环境变量，"
                                "也不在本步骤的 env: 里（真实环境里是空串）")
    # 去重语义 = 「真的推出去了才记标记」：记标记的步骤必须排在推送之后，存 cache 必须以记标记成功为条件
    if "mark" in order and "push" in order and order["mark"] < order["push"]:
        problems.append("记标记的步骤（mark）必须排在推送步骤（push）之后：先记后推，推失败了就不会再提醒")
    if save is not None and str(save.get("if", "")).strip() != "steps.mark.outcome == 'success'":
        problems.append("存标记的条件必须是 steps.mark.outcome == 'success'（标记只跟着记标记的步骤走）")
    return problems


def expect(name, result, pushes, red, summary_has=(), log_has=(), marked=None):
    """一幕的断言：推几条、红不红（红 = 恰好在最后一步 'final' 变红，中间步骤不许失败）、
    有没有存标记（marked：True / False / None 不关心）、摘要 / 日志里有什么。返回问题清单（空 = 符合）。"""
    if isinstance(summary_has, str):
        summary_has = (summary_has,)
    problems = []
    if result["pushes"] != pushes:
        problems.append(f"推送端应该收到 {pushes} 条，实际 {result['pushes']}")
    wanted = "final" if red else None
    if result["failed_at"] != wanted:
        problems.append(f"这一轮{'应该在最后一步变红' if red else '不应该变红'}，实际失败的步骤是 {result['failed_at']}")
    for text in summary_has:
        if text not in result["summary"]:
            problems.append(f"摘要里应该有「{text}」，实际：{result['summary']!r}")
    for step_id, text in log_has:
        if text not in result["logs"].get(step_id, ""):
            problems.append(f"步骤 {step_id} 的日志里应该有「{text}」，实际：{result['logs'].get(step_id, '')!r}")
    if marked is True and not result["cache_saved"]:
        problems.append("应该存「今天提醒过了」的标记，实际没存")
    if marked is False and result["cache_saved"]:
        problems.append(f"不该存「今天提醒过了」的标记，实际存了 {result['cache_saved']}")
    return [f"{name}：{problem}" for problem in problems]


REAL_MODE = "(github.event_name == 'schedule' || inputs.scenario == '' || inputs.scenario == 'real')"

SCENES = ("healthy", "first", "again", "push_fail", "no_secret", "api_error", "real_push", "real_nopush",
          "drill_not_taking", "drill_healthy")
# 全部演下来推送端收到的条数：定时第一次 + 定时推送失败（请求到了、端返回 500）+ 定时 API 500（self-error）+ 手动 real+push
TOTAL_PUSHES = 4


def validate(doc, only=None):
    """返回问题清单（空 = 通过）。only：只演指定的几幕（自测的坏样本各只需要一两幕）；默认全演。"""
    problems = static_problems(doc)
    want = set(SCENES) if only is None else set(only) & set(SCENES)
    cache, results, paths = set(), {}, []
    with FakeServer({"/key/": (200, {"code": 200}, {})}) as push:
        if want & {"healthy", "drill_healthy"}:
            with api_server("healthy") as api:
                if "healthy" in want:
                    results["healthy"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push)
                if "drill_healthy" in want:
                    results["drill_healthy"] = simulate(
                        doc, event="workflow_dispatch", inputs={"scenario": "healthy", "push": True},
                        cache=set(), api=api, push=push)
        with api_server("not-taking") as api:
            if "first" in want or "again" in want:       # 这两幕共用一个 cache：第二次那一幕要命中第一次留下的标记
                results["first"] = simulate(doc, event="schedule", inputs={}, cache=cache, api=api, push=push)
                results["again"] = simulate(doc, event="schedule", inputs={}, cache=cache, api=api, push=push)
            if "push_fail" in want:
                push.routes["/key/"] = (500, {"message": "boom"}, {})
                results["push_fail"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push)
                push.routes["/key/"] = (200, {"code": 200}, {})
            if "real_push" in want:
                results["real_push"] = simulate(doc, event="workflow_dispatch", inputs={"scenario": "real", "push": True},
                                                cache=set(), api=api, push=push)
            if "real_nopush" in want:
                results["real_nopush"] = simulate(doc, event="workflow_dispatch", inputs={"scenario": "real", "push": False},
                                                  cache=set(), api=api, push=push)
            if "no_secret" in want:
                results["no_secret"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push,
                                                push_url="")
            if "drill_not_taking" in want:
                results["drill_not_taking"] = simulate(
                    doc, event="workflow_dispatch", inputs={"scenario": "not-taking", "push": True},
                    cache=set(), api=api, push=push)
        if "api_error" in want:
            with api_server("api_error") as api:
                results["api_error"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push)
        paths = [urllib.parse.unquote(r["path"]) for r in push.requests]

    if "healthy" in want:
        problems += expect("定时·健康", results["healthy"], pushes=0, red=False, marked=False,
                           summary_has=("都能接活", "推送：没有问题，不需要", "标记：没有问题，不需要"))
    if "first" in want or "again" in want:
        first, again = results["first"], results["again"]
        problems += expect("定时·接不了活（第一次）", first, pushes=1, red=True, marked=True,
                           summary_has=("quitenote-ui-xyz 上没有在跑的 job", "推送：已推送",
                                        "标记：已记（今天同一个问题集合不再推）"),
                           log_has=(("push", "push http 200"),))
        key = first["dedup_key"] or ""
        if not re.fullmatch(r"runner-heartbeat-[0-9a-f]{12}-\d{4}-\d{2}-\d{2}", key):
            problems.append(f"去重的 cache key 形状不对：{key!r}")
        if key not in first["cache_saved"]:
            problems.append("第一次发现问题、推送成功之后没有把提醒标记存进 cache")
        if "again" in want:
            problems += expect("定时·接不了活（同一天第二次，不重复推）", again, pushes=0, red=True, marked=False,
                               summary_has=("推送：今天已提醒过，不推", "标记：今天已经记过（命中去重）"))
            if not again["dedup_hit"]:
                problems.append("同一天同一个问题集合第二次没有命中去重标记")
    if "push_fail" in want:
        problems += expect("定时·推送失败", results["push_fail"], pushes=1, red=True, marked=False,
                           summary_has=("推送：推送失败", "标记：推送没成功，没记（下一轮会重试）"),
                           log_has=(("push", "::warning::手机推送失败"),))
        if "push" not in results["push_fail"]["ran"]:
            problems.append("定时·推送失败：推送步骤没跑")
    if "no_secret" in want:
        problems += expect("定时·没配 PHONE_PUSH_URL", results["no_secret"], pushes=0, red=True, marked=False,
                           summary_has=("推送：推送失败", "标记：推送没成功，没记（下一轮会重试）"),
                           log_has=(("push", "::warning::PHONE_PUSH_URL 未配置"),))
    if "api_error" in want:
        results["api_error"].setdefault("outputs", {})
        problems += expect("定时·API 500", results["api_error"], pushes=1, red=True, marked=True,
                           log_has=(("check", "::error title=self-error::心跳自己没跑成"),))
        if not [p for p in paths if "心跳自己没跑成" in p]:
            problems.append("API 500 时推手机的正文里应该有「心跳自己没跑成」")
    if "real_push" in want:
        problems += expect("手动 real + push=true", results["real_push"], pushes=1, red=True, marked=True,
                           summary_has=("推送：已推送",))
    if "real_nopush" in want:
        problems += expect("手动 real + push=false", results["real_nopush"], pushes=0, red=True, marked=False,
                           summary_has=("推送：手动运行且没勾 push，不推", "标记：没推出去，没记"))
        if "mark" in results["real_nopush"]["ran"]:
            problems.append("手动 real + push=false：不该写标记（会把当天真实告警的名额占掉），mark 步骤却跑了")
    if "drill_not_taking" in want:
        problems += expect("演练样本 not-taking（永不真推、不变红）", results["drill_not_taking"], pushes=0,
                           red=False, marked=True, summary_has=("ci-box-smoke 上没有在跑的 job", "推送：演练样本不推",
                                                                "标记：已记（今天同一个问题集合不再推）"),
                           log_has=(("check", "[dry] 会推送给手机"),))
        drill_key = results["drill_not_taking"]["dedup_key"] or ""
        real_key = results.get("first", results.get("real_push", results.get("real_nopush", {}))).get("dedup_key")
        if drill_key and real_key and drill_key == real_key:
            problems.append("演练样本的指纹和真实状态的指纹撞了（演练会占掉真实告警的去重名额）")
    if "drill_healthy" in want:
        problems += expect("演练样本 healthy", results["drill_healthy"], pushes=0, red=False, marked=False,
                           summary_has=("都能接活",))
    for path in paths:
        if PUSH_TITLE not in path or "/key/" not in path:
            problems.append(f"推送请求的形状不对：{path[:120]}")
    if want == set(SCENES) and len(paths) != TOTAL_PUSHES:
        problems.append(f"全部演下来推送端应该正好收到 {TOTAL_PUSHES} 条"
                        f"（定时第一次 + 定时推送失败 + 定时 API 500 + 手动 real+push），实际 {len(paths)}")
    return problems


def main():
    problems = validate(yaml.safe_load(open(WORKFLOW, encoding="utf-8")))
    for problem in problems:
        print("✗ " + problem)
    if problems:
        print(f"FAILED（{len(problems)} 个问题）")
        return 1
    print(f"✓ runner-heartbeat.yml：静态检查 + 本地演了 {len(SCENES)} 幕，全部符合预期")
    return 0


if __name__ == "__main__":
    sys.exit(main())

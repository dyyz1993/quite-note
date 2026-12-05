#!/usr/bin/env python3
"""runner-heartbeat.yml 的本地自检：解析它，并把每一段 run 原样在本地「演」一遍（对应 AGENTS「改 workflow 推送前的两道本地验证」）。

    python3 tools/validate_runner_heartbeat_workflow.py        # 需要 PyYAML；全程不联网、不碰 GitHub、不推手机

做什么：
  1. 整份 workflow 用 yaml.safe_load 能解析，静态断言：只有 schedule / workflow_dispatch 两种触发、
     权限只有 actions:read + contents:read、跑在托管 runner 上、用到的 action 都在白名单里、
     去重的 cache 步骤 restore 带 lookup-only 且 key 和 save 的一致；
  2. 把 job 里的步骤按顺序在本地执行：run 段原文交给 `bash --noprofile --norc -eo pipefail`（GitHub 的默认 shell），
     `${{ … }}` 表达式用一个只认本 workflow 用到的语法子集的小求值器算，cache / checkout 步骤用桩替身；
     Actions API 和推送端都是本地假服务。
     演的几幕：定时·健康 / 定时·离线（推一条）/ 同一天再离线（不重复推）/ 演练样本离线（不推、不变红）/
     演练样本健康 / 演练 real+push（推）/ 演练 real 不推 / 没配 PHONE_PUSH_URL。
     断言每一步该不该跑、推送端收到了几条、job 最后红不红、摘要和日志里有什么。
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
    def __init__(self, routes):
        self.routes, self.requests = routes, []
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                parsed = urllib.parse.urlsplit(self.path)
                route = owner.routes.get(parsed.path)
                if route is None:                   # 推送地址的路径里带着标题正文：按前缀找
                    prefixes = [k for k in owner.routes if parsed.path.startswith(k)]
                    route = owner.routes[max(prefixes, key=len)] if prefixes else (404, {"message": "no route"})
                owner.requests.append({"path": parsed.path, "query": parsed.query})
                payload = json.dumps(route[1]).encode()
                self.send_response(route[0])
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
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


def api_server(status):
    runners = [{"name": name, "status": status, "busy": False, "labels": [{"name": "self-hosted"}]}
               for name in ("macos-heavy-main", "quitenote-ui-xyz")]
    return FakeServer({"/repos/o/r/actions/runners": (200, {"total_count": len(runners), "runners": runners}),
                       "/repos/o/r/actions/runs": (200, {"total_count": 0, "runs": []})})


# ---------------------------------------------------------------------------
# 把 job 演一遍
# ---------------------------------------------------------------------------
def parse_outputs(path):
    """读 $GITHUB_OUTPUT：`key=value` 或 `key<<EOF … EOF`。"""
    outputs, lines, index = {}, [], 0
    if os.path.exists(path):
        lines = open(path, encoding="utf-8").read().splitlines()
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
               "inputs": inputs, "secrets": {"PHONE_PUSH_URL": push_url}, "steps": {}}
        result = {"ran": [], "pushes_before": len(push.requests), "failed_at": None, "cache_saved": [],
                  "dedup_key": None, "dedup_hit": None, "logs": {}}
        for index, step in enumerate(doc["jobs"][JOB]["steps"]):
            step_id = step.get("id") or f"step{index}"
            if "if" in step and not truthy(evaluate(parse(tokenize(step["if"])), ctx)):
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
                env = {k: v for k, v in os.environ.items() if k not in ("GITHUB_OUTPUT", "GITHUB_ENV")}
                env.update({render(k, ctx): render(v, ctx) for k, v in (step.get("env") or {}).items()})
                env.update(HOME=work, GITHUB_OUTPUT=output_file, GITHUB_SUMMARY=summary_file,
                           GITHUB_EVENT_NAME=event, GITHUB_RUN_ID="4242", GITHUB_REPOSITORY="o/r",
                           GITHUB_SERVER_URL="https://github.com", GITHUB_TOKEN="fake-token",
                           QN_HEALTH_API_ROOT=api.url, RUNNER_TEMP=os.path.join(work, "tmp"))
                process = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", render(step["run"], ctx)],
                    cwd=work, env=env, capture_output=True, text=True)
                result["logs"][step_id] = process.stdout + process.stderr
                if process.returncode != 0 and not step.get("continue-on-error"):
                    result["failed_at"] = step_id
                    break
            outputs = parse_outputs(output_file) if step_id == "check" else {}
            if step.get("uses") == "actions/cache/restore@v4":
                outputs["cache-hit"] = "true" if result["dedup_hit"] else "false"
            ctx["steps"][step_id] = {"outputs": outputs}
        result["pushes"] = len(push.requests) - result["pushes_before"]
        result["summary"] = open(summary_file, encoding="utf-8").read() if os.path.exists(summary_file) else ""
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
    for step in job["steps"]:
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
    return problems


def expect(name, result, pushes, red, summary_has="", log_has=()):
    """一幕的断言：推几条、红不红（红 = 恰好在最后一步 'final' 变红，中间步骤不许失败）、摘要 / 日志里有什么。
    返回问题清单（空 = 符合）。"""
    problems = []
    if result["pushes"] != pushes:
        problems.append(f"推送端应该收到 {pushes} 条，实际 {result['pushes']}")
    wanted = "final" if red else None
    if result["failed_at"] != wanted:
        problems.append(f"这一轮{'应该在最后一步变红' if red else '不应该变红'}，实际失败的步骤是 {result['failed_at']}")
    if summary_has and summary_has not in result["summary"]:
        problems.append(f"摘要里应该有「{summary_has}」，实际：{result['summary']!r}")
    for step_id, text in log_has:
        if text not in result["logs"].get(step_id, ""):
            problems.append(f"步骤 {step_id} 的日志里应该有「{text}」，实际：{result['logs'].get(step_id, '')!r}")
    return [f"{name}：{problem}" for problem in problems]


REAL_MODE = "(github.event_name == 'schedule' || inputs.scenario == '' || inputs.scenario == 'real')"


SCENES = ("healthy", "first", "again", "drill_offline", "real_push", "real_nopush", "no_secret", "drill_healthy")
DRILL = {"scenario": "offline", "push": True}


def validate(doc, only=None):
    """返回问题清单（空 = 通过）。only：只演指定的几幕（自测的坏样本各只需要一两幕）；默认全演。"""
    problems = static_problems(doc)
    want = set(SCENES) if only is None else set(only) & set(SCENES)
    cache, results, paths = set(), {}, []
    with FakeServer({"/key/": (200, {"code": 200})}) as push:
        if want & {"healthy", "drill_healthy"}:
            with api_server("online") as api:
                if "healthy" in want:
                    results["healthy"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push)
                if "drill_healthy" in want:
                    results["drill_healthy"] = simulate(
                        doc, event="workflow_dispatch", inputs={"scenario": "healthy", "push": True},
                        cache=set(), api=api, push=push)
        with api_server("offline") as api:
            if "first" in want or "again" in want:       # 这两幕共用一个 cache：第二天那一幕要命中第一次留下的标记
                results["first"] = simulate(doc, event="schedule", inputs={}, cache=cache, api=api, push=push)
                results["again"] = simulate(doc, event="schedule", inputs={}, cache=cache, api=api, push=push)
            if "drill_offline" in want:
                results["drill_offline"] = simulate(doc, event="workflow_dispatch", inputs=dict(DRILL),
                                                    cache=set(), api=api, push=push)
            if "real_push" in want:
                results["real_push"] = simulate(doc, event="workflow_dispatch", inputs={"scenario": "real", "push": True},
                                                cache=set(), api=api, push=push)
            if "real_nopush" in want:
                results["real_nopush"] = simulate(doc, event="workflow_dispatch", inputs={"scenario": "real", "push": False},
                                                  cache=set(), api=api, push=push)
            if "no_secret" in want:
                results["no_secret"] = simulate(doc, event="schedule", inputs={}, cache=set(), api=api, push=push,
                                                push_url="")
        paths = [urllib.parse.unquote(r["path"]) for r in push.requests]

    if "healthy" in want:
        problems += expect("定时·健康", results["healthy"], pushes=0, red=False, summary_has="都能接活")
    if "first" in want or "again" in want:
        first, again = results["first"], results["again"]
        problems += expect("定时·离线（第一次）", first, pushes=1, red=True, summary_has="quitenote-ui-xyz 离线",
                           log_has=(("push", "push http 200"),))
        key = first["dedup_key"] or ""
        if not re.fullmatch(r"runner-heartbeat-[0-9a-f]{12}-\d{4}-\d{2}-\d{2}", key):
            problems.append(f"去重的 cache key 形状不对：{key!r}")
        if key not in first["cache_saved"]:
            problems.append("第一次发现问题后没有把提醒标记存进 cache")
        if "again" in want:
            problems += expect("定时·离线（同一天第二次，不重复推）", again, pushes=0, red=True)
            if not again["dedup_hit"]:
                problems.append("同一天同一个问题集合第二次没有命中去重标记")
    if "real_push" in want:
        problems += expect("演练 real + push=true", results["real_push"], pushes=1, red=True)
    if "real_nopush" in want:
        problems += expect("演练 real + push=false", results["real_nopush"], pushes=0, red=True)
    if "no_secret" in want:
        problems += expect("没配 PHONE_PUSH_URL", results["no_secret"], pushes=0, red=True,
                           log_has=(("push", "PHONE_PUSH_URL 未配置，跳过"),))
    if "drill_offline" in want:
        problems += expect("演练样本 offline（永不真推、不变红）", results["drill_offline"], pushes=0, red=False,
                           summary_has="ci-box-smoke 离线", log_has=(("check", "[dry] 会推送给手机"),))
    if "drill_healthy" in want:
        problems += expect("演练样本 healthy", results["drill_healthy"], pushes=0, red=False, summary_has="都能接活")
    for path in paths:
        if PUSH_TITLE not in path or "/key/" not in path:
            problems.append(f"推送请求的形状不对：{path[:120]}")
    if want == set(SCENES) and len(paths) != 2:
        problems.append(f"全部演下来推送端应该正好收到 2 条（定时第一次 + 演练 real+push），实际 {len(paths)}")
    return problems


def main():
    problems = validate(yaml.safe_load(open(WORKFLOW, encoding="utf-8")))
    for problem in problems:
        print("✗ " + problem)
    if problems:
        print(f"FAILED（{len(problems)} 个问题）")
        return 1
    print("✓ runner-heartbeat.yml：静态检查 + 本地演了 8 幕，全部符合预期")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""冒烟证据产物收口：只保留最近 KEEP 份 QuiteNoteUI-*，更早的删除。

截图和录屏是构建产物，只留在 Actions 产物里，不进仓库（2026-12-03 起；此前每次 PASS 后推到
gh-pages 的 ui-baseline/ 快照已停并移除——32 份 × ~100 MB 把 Pages 顶到 2.96 GB，而 appcast
也托管在同一个 Pages 上）。产物的保留期按天算（upload-artifact 的 retention-days），GitHub 没有
"按份数保留"的设置，所以每次冒烟结束后跑一遍这个脚本把条数收住。

用法:
  python3 prune_evidence_artifacts.py --keep 5 [--prefix QuiteNoteUI-] [--repo owner/repo] [--dry-run]

环境变量:
  GITHUB_TOKEN        删除产物需要 actions: write
  GITHUB_REPOSITORY   owner/repo；--repo 优先
  QN_PRUNE_DRY_RUN=1  等同 --dry-run（工作流里的 run 段原样拿到本地执行时用）

退出码: 0 = 成功（包括没有可删的）；1 = 拉列表或删除失败（工作流里 continue-on-error，不拦冒烟）
"""

import argparse
import json
import os
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"


def select_prune(artifacts, keep, prefix):
    """按创建时间倒序，返回第 keep 份之后、名字以 prefix 开头且未过期的产物。

    artifacts 是产物列表接口里的 artifacts 数组（顺序任意）。已过期的产物不占名额
    （它们已经不在存储里），也不需要再删。
    """
    if keep < 0:
        raise ValueError(f"keep 不能为负：{keep}")
    mine = [a for a in artifacts if a["name"].startswith(prefix) and not a.get("expired")]
    mine.sort(key=lambda a: (a["created_at"], a["id"]), reverse=True)
    return mine[keep:]


def _request(url, token, method="GET"):
    req = urllib.request.Request(
        url,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "quite-note-ui-smoke",
        },
    )
    return urllib.request.urlopen(req, timeout=30)


def list_artifacts(repo, token, prefix):
    """翻页拉全部产物，只留名字以 prefix 开头的（字段也只留后面用得到的）。"""
    out = []
    page = 1
    while True:
        with _request(f"{API}/repos/{repo}/actions/artifacts?per_page=100&page={page}", token) as resp:
            data = json.load(resp)
        batch = data.get("artifacts", [])
        for a in batch:
            if a["name"].startswith(prefix):
                out.append({k: a.get(k) for k in ("id", "name", "created_at", "expired", "size_in_bytes")})
        if len(batch) < 100:
            return out
        page += 1


def delete_artifact(repo, token, artifact_id):
    with _request(f"{API}/repos/{repo}/actions/artifacts/{artifact_id}", token, method="DELETE") as resp:
        return resp.status


def main(argv=None):
    ap = argparse.ArgumentParser(description="只保留最近 KEEP 份冒烟证据产物")
    ap.add_argument("--keep", type=int, default=5)
    ap.add_argument("--prefix", default="QuiteNoteUI-")
    ap.add_argument("--repo", default=os.environ.get("GITHUB_REPOSITORY"))
    ap.add_argument("--dry-run", action="store_true",
                    default=os.environ.get("QN_PRUNE_DRY_RUN") == "1")
    args = ap.parse_args(argv)

    token = os.environ.get("GITHUB_TOKEN")
    if not args.repo or not token:
        print("缺 --repo / GITHUB_REPOSITORY 或 GITHUB_TOKEN", file=sys.stderr)
        return 1

    try:
        artifacts = list_artifacts(args.repo, token, args.prefix)
        victims = select_prune(artifacts, args.keep, args.prefix)
        total_mb = sum(v["size_in_bytes"] or 0 for v in victims) / 1e6
        print(f"{args.prefix}* 共 {len(artifacts)} 份，保留最近 {args.keep} 份，"
              f"要删 {len(victims)} 份（{total_mb:.0f} MB）")
        for v in victims:
            if args.dry_run:
                print(f"  [dry-run] 将删除 {v['id']} {v['name']} {v['created_at']}")
                continue
            delete_artifact(args.repo, token, v["id"])
            print(f"  已删除 {v['id']} {v['name']} {v['created_at']}")
    except (urllib.error.URLError, OSError, ValueError, KeyError) as e:
        body = e.read()[:200] if hasattr(e, "read") else b""
        print(f"产物收口失败：{e} {body!r}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

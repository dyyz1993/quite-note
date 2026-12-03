#!/usr/bin/env python3
"""把一轮冒烟证据（manifest / report / screenshots）做成一个静态画廊网页。

截图是构建产物：网页只在部署时由 Actions 产物现场生成（.github/workflows/pages.yml），
不进仓库。每次部署覆盖上一轮，所以页面上永远只有最新一轮；历史证据在 Actions 产物里
（日常提交最近 5 份 + 发版轮）。

用法:
  python3 build_evidence_gallery.py --run-dir <证据目录> --out <输出目录>
                                    [--run-url URL] [--artifact-url URL]

依赖 Pillow：把 2880x1800 的 PNG 缩成 1440 宽的 JPEG（整页约 4 MB）。
"""

import argparse
import html
import json
import re
import sys
from pathlib import Path

from PIL import Image

THUMB_WIDTH = 1440
JPEG_QUALITY = 82
# 报告里有的写 screenshots/x.png，有的只写文件名（toolbar 的 frames=…）
SHOT_IN_TEXT = re.compile(r"(?:screenshots/)?([\w.\-]+\.png)")
TIMESTAMP_SUFFIX = re.compile(r"-(\d{9,})$")

PAGE_CSS = """
:root { color-scheme: dark; --bg:#0d1117; --card:#161b22; --border:#30363d; --text:#e6edf3; --muted:#8b949e; --pass:#3fb950; --fail:#f85149; --link:#58a6ff; }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--text); font:15px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC","Hiragino Sans GB","Segoe UI",Helvetica,Arial,sans-serif; }
header, main { max-width:1500px; margin:0 auto; padding:24px 20px; }
header { padding-bottom:0; }
h1 { font-size:22px; margin:0 0 6px; }
h2 { font-size:17px; margin:36px 0 12px; padding-top:18px; border-top:1px solid var(--border); }
.badge { display:inline-block; padding:2px 10px; border-radius:12px; font-weight:600; font-size:13px; color:#fff; background:var(--pass); }
.badge.fail { background:var(--fail); }
.meta { display:flex; flex-wrap:wrap; gap:6px 22px; color:var(--muted); font-size:13px; margin:10px 0 0; }
.meta a { color:var(--link); text-decoration:none; }
table { border-collapse:collapse; margin-top:18px; font-size:14px; }
th, td { border:1px solid var(--border); padding:6px 12px; text-align:left; }
th { background:var(--card); }
td.num { text-align:right; font-variant-numeric:tabular-nums; }
.grid { display:grid; grid-template-columns:repeat(auto-fill, minmax(420px, 1fr)); gap:14px; }
figure { margin:0; background:var(--card); border:1px solid var(--border); border-radius:8px; overflow:hidden; }
figure img { display:block; width:100%; height:auto; }
figcaption { padding:6px 10px; color:var(--muted); font-size:12px; font-family:ui-monospace,SFMono-Regular,Menlo,monospace; }
footer { color:var(--muted); font-size:12px; max-width:1500px; margin:0 auto; padding:12px 20px 40px; }
@media (max-width:520px) { .grid { grid-template-columns:1fr; } }
"""


def short_label(filename):
    """launch-1796263530.png → launch；screenshot-toolbar-frame-stage2_widened-179….png → screenshot-toolbar · stage2_widened"""
    stem = Path(filename).stem
    stem = TIMESTAMP_SUFFIX.sub("", stem)
    stem = stem.replace("-before", " · before")
    stem = stem.replace("-frame-stage", " · stage")
    stem = stem.replace("-open", " · open")
    return stem


def collect_screenshots(results):
    """按用例顺序收集报告里引用到的截图名（去重；同一张只归第一个引用它的用例）。"""
    seen = set()
    per_case = []
    for r in results:
        names = []
        for text in (r.get("reason") or "", r.get("evidence") or ""):
            for name in SHOT_IN_TEXT.findall(text):
                if name not in seen:
                    seen.add(name)
                    names.append(name)
        per_case.append((r, names))
    return per_case


def make_thumb(src, dest):
    """PNG → 1440 宽 JPEG；返回 (宽, 高, 字节数)。"""
    with Image.open(src) as im:
        im = im.convert("RGB")
        if im.width > THUMB_WIDTH:
            height = round(im.height * THUMB_WIDTH / im.width)
            im = im.resize((THUMB_WIDTH, height), Image.LANCZOS)
        size = im.size
        im.save(dest, "JPEG", quality=JPEG_QUALITY, optimize=True)
    return size + (dest.stat().st_size,)


def render_html(title, manifest, per_case, thumbs, run_url, artifact_url):
    status = "PASS"
    failed = [r for r, _ in per_case if r.get("status") != "PASS"]
    if failed:
        status = "FAIL"
    commit = manifest.get("git_commit", "")
    if commit:
        commit_html = (f"<span>commit <a href=\"https://github.com/dyyz1993/quite-note/commit/{commit}\">{html.escape(commit[:8])}</a>"
                       + (f" · {html.escape(manifest['git_describe'])}" if manifest.get("git_describe") else "")
                       + "</span>")
    else:
        commit_html = "<span>commit -</span>"
    parts = [
        "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\">",
        "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">",
        f"<title>{html.escape(title)}</title><style>{PAGE_CSS}</style></head><body>",
        "<header>",
        f"<h1>{html.escape(title)} <span class=\"badge{' fail' if status == 'FAIL' else ''}\">{status}</span></h1>",
        "<div class=\"meta\">",
        f"<span>run <code>{html.escape(manifest.get('run_id', ''))}</code></span>",
        commit_html,
        f"<span>{html.escape(manifest.get('started_at', ''))}</span>",
        f"<span>macOS {html.escape(manifest.get('macos_version', ''))}</span>",
        f"<span>{html.escape(manifest.get('display_topology', ''))}</span>",
        f"<span>套件 {html.escape(manifest.get('suite_version', ''))}</span>",
        (f"<span><a href=\"{html.escape(run_url)}\">GitHub 运行页</a></span>" if run_url else ""),
        (f"<span><a href=\"{html.escape(artifact_url)}\">完整证据包（含录屏）</a></span>" if artifact_url else ""),
        "</div>",
        "<table><tr><th>用例</th><th>结果</th><th>耗时</th></tr>",
    ]
    for r, _ in per_case:
        parts.append(
            f"<tr><td>{html.escape(r.get('name', ''))}</td><td>{html.escape(r.get('status', ''))}</td>"
            f"<td class=\"num\">{int(r.get('duration_ms') or 0)} ms</td></tr>"
        )
    parts.append("</table></header><main>")
    for r, names in per_case:
        if not names:
            continue
        parts.append(f"<h2>{html.escape(r.get('name', ''))}</h2><div class=\"grid\">")
        for name in names:
            thumb = thumbs.get(name)
            if not thumb:
                continue
            w, h, _, href = thumb
            parts.append(
                f"<figure><a href=\"{href}\" target=\"_blank\" rel=\"noopener\">"
                f"<img src=\"{href}\" loading=\"lazy\" width=\"{w}\" height=\"{h}\" alt=\"{html.escape(name)}\"></a>"
                f"<figcaption>{html.escape(short_label(name))}</figcaption></figure>"
            )
        parts.append("</div>")
    parts.append("</main>")
    parts.append(
        "<footer>截图是构建产物，本页每次冒烟后由 Actions 产物现场重新生成并覆盖；"
        "历史证据在对应运行的产物 QuiteNoteUI-&lt;commit&gt; 里（日常提交保留最近 5 份，发版轮保留 90 天）。</footer>"
    )
    parts.append("</body></html>")
    return "\n".join(parts)


def main(argv=None):
    ap = argparse.ArgumentParser(description="把一轮冒烟证据做成静态画廊网页")
    ap.add_argument("--run-dir", required=True, help="证据目录（含 manifest.json / report.json / screenshots/）")
    ap.add_argument("--out", required=True, help="输出目录（会成为站点的 ui-evidence/ 子目录）")
    ap.add_argument("--run-url", default="")
    ap.add_argument("--artifact-url", default="")
    ap.add_argument("--title", default="Quite Note UI 冒烟证据")
    args = ap.parse_args(argv)

    run_dir, out = Path(args.run_dir), Path(args.out)
    try:
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        report = json.loads((run_dir / "report.json").read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        print(f"证据目录不完整（{run_dir}）：{e}", file=sys.stderr)
        return 1

    per_case = collect_screenshots(report.get("results", []))
    shots_dir = out / "shots"
    shots_dir.mkdir(parents=True, exist_ok=True)
    thumbs = {}
    for _, names in per_case:
        for name in names:
            src = run_dir / "screenshots" / name
            if name in thumbs or not src.is_file():
                continue
            dest = shots_dir / (Path(name).stem + ".jpg")
            w, h, size = make_thumb(src, dest)
            thumbs[name] = (w, h, size, f"shots/{dest.name}")

    (out / "index.html").write_text(
        render_html(args.title, manifest, per_case, thumbs, args.run_url, args.artifact_url),
        encoding="utf-8",
    )
    latest = {
        "run_id": manifest.get("run_id"),
        "git_commit": manifest.get("git_commit"),
        "git_describe": manifest.get("git_describe"),
        "started_at": manifest.get("started_at"),
        "status": report.get("status"),
        "screenshots": len(thumbs),
        "url": "https://dyyz1993.github.io/quite-note/ui-evidence/",
    }
    (out / "latest.json").write_text(json.dumps(latest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    total = sum(t[2] for t in thumbs.values())
    print(f"画廊已生成：{len(thumbs)} 张截图，{total / 1e6:.1f} MB → {out / 'index.html'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

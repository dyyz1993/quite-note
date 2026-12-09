#!/usr/bin/env python3
"""把一轮冒烟证据（manifest / report / screenshots）做成一个静态画廊网页。

截图是构建产物：网页只在部署时由 Actions 产物现场生成（.github/workflows/pages.yml），
不进仓库。每次部署覆盖上一轮，所以页面上永远只有最新一轮；历史证据在 Actions 产物里
（日常提交最近 5 份 + 发版轮）。

页面按「这轮改了什么」分组：
  * 本轮改动重点——改动文件按 operations.json 的 suite_info.<用例>.area 映射到的用例，排最前；
  * 基础回归（能打开 / 能搜索）——其余用例，默认折叠。
每张截图带说明（suite_info.<用例>.shots，缺省写"该用例结束时的画面"），每个用例写"检查了什么"和实测结果。

用法:
  python3 build_evidence_gallery.py --run-dir <证据目录> --out <输出目录>
                                    --suite-info tools/ui-smoke/operations.json
                                    [--changed-files <每行一个改动路径的文件>]
                                    [--run-url URL] [--artifact-url URL]

依赖 Pillow：把 2880x1800 的 PNG 缩成 1440 宽的 JPEG（整页约 1.5 MB）。
"""

import argparse
import html
import json
import re
import sys
from collections import Counter
from pathlib import Path

from PIL import Image

THUMB_WIDTH = 1440
JPEG_QUALITY = 82
# 报告里有的写 screenshots/x.png，有的只写文件名（toolbar 的 frames=…）
SHOT_IN_TEXT = re.compile(r"(?:screenshots/)?([\w.\-]+\.png)")
TIMESTAMP_SUFFIX = re.compile(r"-(\d{9,})$")
# 改到这两个文件等于所有界面用例都受影响（与 run_ui_smoke.sh 的增量选套件规则一致）
EVERYTHING_FILES = {"Package.swift", "build-app.sh"}

PAGE_CSS = """
:root { color-scheme: dark; --bg:#0d1117; --card:#161b22; --border:#30363d; --text:#e6edf3; --muted:#8b949e; --pass:#3fb950; --fail:#f85149; --focus:#d29922; --link:#58a6ff; }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--text); font:15px/1.6 -apple-system,BlinkMacSystemFont,"PingFang SC","Hiragino Sans GB","Segoe UI",Helvetica,Arial,sans-serif; }
header, main { max-width:1500px; margin:0 auto; padding:24px 20px; }
header { padding-bottom:0; }
h1 { font-size:22px; margin:0 0 6px; }
h2 { font-size:17px; margin:30px 0 8px; padding-top:16px; border-top:1px solid var(--border); }
.badge { display:inline-block; padding:2px 10px; border-radius:12px; font-weight:600; font-size:13px; color:#fff; background:var(--pass); vertical-align:middle; }
.badge.fail { background:var(--fail); }
.badge.focus { background:var(--focus); color:#0d1117; margin-left:8px; }
.meta { display:flex; flex-wrap:wrap; gap:6px 22px; color:var(--muted); font-size:13px; margin:10px 0 0; }
.meta a, .changes a { color:var(--link); text-decoration:none; }
.changes { margin-top:16px; padding:12px 16px; background:var(--card); border:1px solid var(--border); border-left:4px solid var(--focus); border-radius:8px; }
.changes p { margin:4px 0; }
.changes ul { margin:6px 0 0 18px; padding:0; }
.changes code, .measured code { font-family:ui-monospace,SFMono-Regular,Menlo,monospace; font-size:12px; color:var(--muted); }
table { border-collapse:collapse; margin-top:18px; font-size:14px; }
th, td { border:1px solid var(--border); padding:6px 12px; text-align:left; vertical-align:top; }
th { background:var(--card); }
td.num { text-align:right; font-variant-numeric:tabular-nums; white-space:nowrap; }
.muted { color:var(--muted); font-weight:normal; font-size:13px; }
.check { margin:6px 0 2px; }
.measured { margin:0 0 10px; color:var(--muted); font-size:13px; }
details > summary { cursor:pointer; font-size:17px; font-weight:600; margin:30px 0 6px; padding-top:16px; border-top:1px solid var(--border); }
.grid { display:grid; grid-template-columns:repeat(auto-fill, minmax(420px, 1fr)); gap:14px; }
figure { margin:0; background:var(--card); border:1px solid var(--border); border-radius:8px; overflow:hidden; }
figure img { display:block; width:100%; height:auto; }
figcaption { padding:6px 10px; font-size:12px; }
figcaption .what { color:var(--text); }
figcaption .file { color:var(--muted); font-family:ui-monospace,SFMono-Regular,Menlo,monospace; }
footer { color:var(--muted); font-size:12px; max-width:1500px; margin:0 auto; padding:12px 20px 40px; }
@media (max-width:520px) { .grid { grid-template-columns:1fr; } }
"""


def short_label(filename):
    """launch-1796263530.png → launch；screenshot-toolbar-frame-stage2_widened-179….png → screenshot-toolbar · stage2_widened"""
    stem = Path(filename).stem
    stem = TIMESTAMP_SUFFIX.sub("", stem)
    stem = stem.replace("-before", " · before")
    stem = stem.replace("-frame-stage", " · stage")
    stem = stem.replace("-frame-text_", " · ")   # screenshot-text-frame-text_typed → screenshot-text · typed
    stem = stem.replace("-open", " · open")
    stem = stem.replace("-sidebar-hover-rest", " · 悬停说明 基准帧")
    stem = stem.replace("-sidebar-hover-", " · 悬停说明 ")
    stem = stem.replace("-restore-", " · 会话放回 ")
    stem = stem.replace("quick-entry-saved", "quick-entry · 保存之后")
    stem = stem.replace("quick-entry-settings", "quick-entry · 设置页")
    return stem


def shot_kind(filename, suite):
    """截图属于用例里的哪一种画面：stage1_default / open / after（缺省）。"""
    stem = TIMESTAMP_SUFFIX.sub("", Path(filename).stem)
    if stem == suite:
        return "after"
    for prefix in (f"{suite}-frame-", f"{suite}-"):
        if stem.startswith(prefix):
            return stem[len(prefix):] or "after"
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


def focus_suites(changed_files, suite_info):
    """改动文件 → 要重点看的用例。

    返回 (重点用例列表, 非界面改动路径)。映射规则与 run_ui_smoke.sh 增量选套件同一份（suite_info.area），
    只有一点不同：run_ui_smoke.sh 把 Package.swift / build-app.sh 当「全量」，画廊不把它们算成重点——
    全是重点等于没有重点（2026-12-03 改了 build-app.sh 三行 echo，页面上 12 个重点徽章）。
    这类文件归到非界面改动里，由 touches_build() 另行提示「本轮全量回归」。
    """
    changed = [p for p in changed_files if p]
    focus, other = [], []
    for path in changed:
        if any(path.startswith(prefix) for info in suite_info.values() for prefix in info.get("area", [])):
            continue
        other.append(path)
    for suite, info in suite_info.items():
        areas = info.get("area", [])
        if areas and any(path.startswith(tuple(areas)) for path in changed):
            focus.append(suite)
    return focus, other


def touches_build(changed_files):
    """改了 Package.swift / build-app.sh：冒烟跑了全量，页面上要说一声。"""
    return any(p in EVERYTHING_FILES for p in changed_files or [])


def summarize_paths(paths):
    """把路径列表折成「目录（N 个文件）」，仓库根目录下的文件直接列文件名；最多 6 条。"""
    counts = Counter()
    for p in paths:
        path = Path(p)
        counts[path.name if str(path.parent) == "." else str(path.parent) + "/"] += 1
    items = [key if not key.endswith("/") else f"{key}（{n}）" for key, n in counts.most_common(6)]
    more = len(counts) - len(items)
    if more > 0:
        items.append(f"另有 {more} 个目录")
    return items


def caption_for(name, suite, suite_info):
    shots = (suite_info.get(suite) or {}).get("shots", {})
    return shots.get(shot_kind(name, suite), "该用例结束时的画面")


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


def _section(r, names, thumbs, suite_info, focus):
    info = suite_info.get(r.get("name", ""), {})
    badge = '<span class="badge focus">本轮重点</span>' if r.get("name") in focus else ""
    title = info.get("title") or r.get("name", "")
    parts = [f"<h2>{html.escape(title)} <span class=\"muted\">{html.escape(r.get('name', ''))}</span>{badge}</h2>"]
    if info.get("summary"):
        parts.append(f"<p class=\"check\"><b>检查了什么</b>：{html.escape(info['summary'])}</p>")
    if r.get("reason"):
        # flash-notes lists eight hover shots by file name; the gallery picks
        # screenshots up from this very text, so do not cut it short of them
        parts.append(f"<p class=\"measured\">实测：<code>{html.escape(r['reason'][:900])}</code></p>")
    if not names:
        return "".join(parts)
    parts.append("<div class=\"grid\">")
    for name in names:
        thumb = thumbs.get(name)
        if not thumb:
            continue
        w, h, _, href = thumb
        what = html.escape(caption_for(name, r.get("name", ""), suite_info))
        parts.append(
            f"<figure><a href=\"{href}\" target=\"_blank\" rel=\"noopener\">"
            f"<img src=\"{href}\" loading=\"lazy\" width=\"{w}\" height=\"{h}\" alt=\"{html.escape(name)}\"></a>"
            f"<figcaption><div class=\"what\">{what}</div><div class=\"file\">{html.escape(name)}</div></figcaption></figure>"
        )
    parts.append("</div>")
    return "".join(parts)


def render_html(title, manifest, per_case, thumbs, run_url, artifact_url, suite_info, changed_files):
    status = "PASS"
    failed = [r for r, _ in per_case if r.get("status") != "PASS"]
    if failed:
        status = "FAIL"
    focus, other = focus_suites(changed_files, suite_info) if changed_files is not None else ([], [])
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
    ]

    # 本轮改动：先说改了什么，再说该重点看哪几个用例
    parts.append("<div class=\"changes\">")
    if changed_files is None:
        parts.append("<p><b>本轮改动</b>：未提供改动清单。</p>")
    elif not changed_files:
        parts.append("<p><b>本轮改动</b>：相对上一轮成功的冒烟没有文件改动。</p>")
    else:
        titles = [suite_info.get(s, {}).get("title") or s for s in focus]
        headline = f"重点看：{'、'.join(html.escape(t) for t in titles)}" if focus else "没有界面用例受影响，看下面的基础回归即可"
        if touches_build(changed_files):
            headline += "；改了 Package.swift / build-app.sh，本轮全量回归"
        parts.append(f"<p><b>本轮改动</b>（{len(changed_files)} 个文件）→ {headline}</p>")
        ui_paths = [p for p in changed_files if p not in set(other)]
        if ui_paths:
            parts.append("<ul>" + "".join(f"<li><code>{html.escape(item)}</code></li>" for item in summarize_paths(ui_paths)) + "</ul>")
        if other:
            parts.append("<details><summary>非界面改动（不涉及截图，" + str(len(other)) + " 个文件）</summary><ul>"
                         + "".join(f"<li><code>{html.escape(item)}</code></li>" for item in summarize_paths(other)) + "</ul></details>")
    parts.append("</div>")

    parts.append("<table><tr><th>用例</th><th>结果</th><th>耗时</th><th>检查了什么</th></tr>")
    for r, _ in per_case:
        info = suite_info.get(r.get("name", ""), {})
        mark = ' <span class="badge focus">重点</span>' if r.get("name") in focus else ""
        parts.append(
            f"<tr><td>{html.escape(info.get('title') or r.get('name', ''))}{mark}</td><td>{html.escape(r.get('status', ''))}</td>"
            f"<td class=\"num\">{int(r.get('duration_ms') or 0)} ms</td><td>{html.escape(info.get('summary', ''))}</td></tr>"
        )
    parts.append("</table></header><main>")

    focus_cases = [(r, names) for r, names in per_case if r.get("name") in focus]
    basic_cases = [(r, names) for r, names in per_case if r.get("name") not in focus]
    for r, names in focus_cases:
        parts.append(_section(r, names, thumbs, suite_info, focus))
    if basic_cases:
        shown = sum(1 for r, names in basic_cases if names)
        parts.append(f"<details{'' if focus_cases else ' open'}><summary>基础回归（能打开 / 能搜索）：{len(basic_cases)} 个用例，{shown} 张截图</summary>")
        for r, names in basic_cases:
            parts.append(_section(r, names, thumbs, suite_info, focus))
        parts.append("</details>")
    parts.append("</main>")
    parts.append(
        "<footer>截图是构建产物，本页每次冒烟后由 Actions 产物现场重新生成并覆盖；"
        "历史证据在对应运行的产物 QuiteNoteUI-&lt;commit&gt; 里（日常提交保留最近 5 份，发版轮保留 90 天）。"
        "「本轮改动」= 本轮冒烟的提交相对上一轮成功冒烟的提交之间改动的文件。</footer>"
    )
    parts.append("</body></html>")
    return "\n".join(parts)


def main(argv=None):
    ap = argparse.ArgumentParser(description="把一轮冒烟证据做成静态画廊网页")
    ap.add_argument("--run-dir", required=True, help="证据目录（含 manifest.json / report.json / screenshots/）")
    ap.add_argument("--out", required=True, help="输出目录（会成为站点的 ui-evidence/ 子目录）")
    ap.add_argument("--suite-info", required=True, help="tools/ui-smoke/operations.json（suite_info：用例说明与改动映射）")
    ap.add_argument("--changed-files", default="", help="每行一个改动路径；不给则不显示本轮改动")
    ap.add_argument("--run-url", default="")
    ap.add_argument("--artifact-url", default="")
    ap.add_argument("--title", default="Quite Note UI 冒烟证据")
    args = ap.parse_args(argv)

    run_dir, out = Path(args.run_dir), Path(args.out)
    try:
        manifest = json.loads((run_dir / "manifest.json").read_text(encoding="utf-8"))
        report = json.loads((run_dir / "report.json").read_text(encoding="utf-8"))
        suite_info = json.loads(Path(args.suite_info).read_text(encoding="utf-8")).get("suite_info", {})
    except (OSError, ValueError, AttributeError) as e:
        print(f"证据或用例说明不完整（{run_dir} / {args.suite_info}）：{e}", file=sys.stderr)
        return 1
    changed_files = None
    if args.changed_files:
        try:
            changed_files = [l.strip() for l in Path(args.changed_files).read_text(encoding="utf-8").splitlines() if l.strip()]
        except OSError:
            changed_files = None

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
        render_html(args.title, manifest, per_case, thumbs, args.run_url, args.artifact_url, suite_info, changed_files),
        encoding="utf-8",
    )
    latest = {
        "run_id": manifest.get("run_id"),
        "git_commit": manifest.get("git_commit"),
        "git_describe": manifest.get("git_describe"),
        "started_at": manifest.get("started_at"),
        "status": report.get("status"),
        "screenshots": len(thumbs),
        "changed_files": None if changed_files is None else len(changed_files),
        "url": "https://dyyz1993.github.io/quite-note/ui-evidence/",
    }
    (out / "latest.json").write_text(json.dumps(latest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    total = sum(t[2] for t in thumbs.values())
    print(f"画廊已生成：{len(thumbs)} 张截图，{total / 1e6:.1f} MB → {out / 'index.html'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())

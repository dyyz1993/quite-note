#!/usr/bin/env python3
"""CI 工作流的结构护栏：查「YAML 合法、GitHub 却判文件无效」和「接错 runner」这两类错。

为什么单独一份（2026-12-24，PR #261 迁到 GitHub 托管 runner 时连踩两处）：项目规矩要求改 workflow
前整份 `yaml.safe_load` 能解析——但下面这些错 PyYAML 全查不出来，GitHub 那边直接判整个文件无效、
一个 job 都不起来，而「监控类工作流必须在真实环境跑一次」只能等推送后才知道：
  ① job 级的 env: 里引用 runner / steps / env / job 上下文（那里只认 github / needs / vars / secrets / inputs 等）
     → GitHub：「Unrecognized named-value: 'runner'」
  ② 复用别的工作流的 job（uses:）的输入顶到了 job 层（YAML 里是合法的键）
     → GitHub：「Unexpected value 'sha'」
另外钉住这次迁移的结果：
  ③ 除了测试机上的冒烟 job，没有 job 指向自托管 runner（开发机上的 runner 已删除）
  ④ 没有残留的依赖预热（tools/ci-prewarm-swiftpm.sh 已删）

只读、纯 Python，不执行任何 run 段。CI 里由 tools/test_validate_workflow_structure.py 的自测带着跑；
本地手工跑：python3 tools/validate_workflow_structure.py [仓库根目录]
"""
import re
import sys
from pathlib import Path

import yaml

# job 层允许出现的键（GitHub Actions 的 job 语法）
JOB_LEVEL_ALLOWED = {"name", "needs", "runs-on", "if", "uses", "with", "secrets", "steps", "env", "outputs",
                     "timeout-minutes", "continue-on-error", "strategy", "permissions", "environment", "concurrency",
                     "defaults", "container", "services"}
FORBIDDEN_IN_JOB_ENV = re.compile(r"\$\{\{\s*(runner|steps|env|job)\.")
# 还指向自托管 runner 的 job：只有测试机上的冒烟（它需要真机屏幕）
SELF_HOSTED_ALLOWED = {("ui-smoke", "remote-ui-smoke")}


def labels_of(job):
    labels = job.get("runs-on")
    return [labels] if isinstance(labels, str) else list(labels or [])


def problems(repo):
    """返回问题清单，空列表 = 通过。"""
    repo = Path(repo)
    found = []
    for path in sorted((repo / ".github" / "workflows").glob("*.yml")):
        name = path.stem
        try:
            doc = yaml.safe_load(path.read_text(encoding="utf-8"))
        except yaml.YAMLError as exc:
            found.append(f"{name}.yml: 解析不了：{exc}")
            continue
        if not isinstance(doc, dict) or not isinstance(doc.get("jobs"), dict):
            found.append(f"{name}.yml: 没有 jobs")
            continue
        text = yaml.dump(doc, allow_unicode=True)
        if "ci_swiftpm_prewarm" in text or "ci-prewarm-swiftpm" in text:
            found.append(f"{name}.yml: 还有依赖预热没删干净（ci-prewarm-swiftpm.sh 已删）")
        for job_id, job in doc["jobs"].items():
            if not isinstance(job, dict):
                found.append(f"{name}/{job_id}: job 不是一个映射")
                continue
            for key, value in (job.get("env") or {}).items():
                if FORBIDDEN_IN_JOB_ENV.search(str(value)):
                    found.append(f"{name}/{job_id}: job 级 env 的 {key} 引用了 runner/steps 上下文，GitHub 会判整个文件无效"
                                 "——写到步骤的 env 或 run 里")
            stray = sorted(set(job) - JOB_LEVEL_ALLOWED)
            if stray:
                found.append(f"{name}/{job_id}: 这些键放在 job 层是意外的（是不是该缩进到 with: 下面？）{stray}")
            if "self-hosted" in labels_of(job) and (name, job_id) not in SELF_HOSTED_ALLOWED:
                found.append(f"{name}/{job_id}: 还指向自托管 runner {labels_of(job)}——开发机上的 runner 已删除，改用托管的 macOS 镜像")
    return found


def main():
    repo = sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
    found = problems(repo)
    for line in found:
        print("✗", line)
    if found:
        print(f"{len(found)} 个问题")
        return 1
    print("✓ CI 工作流结构：没有放错层的键，没有 job 指向已删除的自托管 runner，没有残留的依赖预热")
    return 0


if __name__ == "__main__":
    sys.exit(main())

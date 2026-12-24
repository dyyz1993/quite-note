#!/usr/bin/env python3
"""本地验证 CI 的接线与改过的 run 段（项目规矩：改 workflow 的 run 段，推送前用 PyYAML 取出原文、
原样执行一遍，不手抄）。2026-12-24 CI 迁到 GitHub 托管 runner 后重写，覆盖：

  通则             委托给 tools/validate_workflow_structure.py（runner 落在哪、没有放错层的键、
                   没有残留的依赖预热；那份在 CI 里由 test_validate_workflow_structure.py 带着跑），
                   这里再钉一遍每个 job 具体在哪个托管镜像上
  ui-smoke.yml     构建 job 跑在托管的 macos-15，产物只经 actions/upload-artifact 交给测试机
                   （不再有「经局域网交给测试机」的 scp 步骤）；Package artifact 步骤原样执行；
                   冒烟 job 的取产物步骤：有局域网副本时 source=lan、没有时 source=github，
                   下载步骤的条件跟着它走；Verify artifact 步骤对真实产出原样执行
  build-macos.yml  跑在托管的 macos-15；fork 的 PR 不跑（拿不到签名证书）；ImageMagick 守卫（装过就不碰 brew）
  test.yml         不再有 actions/cache 和开发机上的路径；macos-15 的单测带 LEGACY_CI_SDK、macos-26 的不带

除了标注「原样执行」的几段，全程离线、只写临时目录，不会碰真机器。
用法：validate_artifact_handoff.py [仓库根目录]（默认取本文件所在的仓库）
"""
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

repo = (Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]).resolve()
sys.path.insert(0, str(repo / "tools"))
import validate_workflow_structure as structure  # noqa: E402

wf_dir = repo / ".github" / "workflows"
docs = {name: yaml.safe_load((wf_dir / f"{name}.yml").read_text()) for name in ("ui-smoke", "test", "build-macos")}
ui, tests, build = docs["ui-smoke"], docs["test"], docs["build-macos"]
print("✓ 三份 workflow 都能被 PyYAML 解析")


def step(job, name):
    for s in job["steps"]:
        if s.get("name") == name:
            return s
    raise SystemExit(f"找不到步骤 {name}")


def sh(cmd, cwd, env, check=True):
    r = subprocess.run(cmd, cwd=str(cwd), env=env, capture_output=True, text=True)
    if check and r.returncode != 0:
        print(r.stdout[-1500:], r.stderr[-1500:])
        raise SystemExit(f"命令失败: {cmd}")
    return r


# ---------- 通则：结构（委托）+ 每个 job 具体的镜像 ----------
found = structure.problems(repo)
assert not found, "\n".join(found)
print("✓ 通则：只有测试机上的冒烟 job 还指向自托管 runner；没有放错层的键；没有残留的依赖预热")

HOSTED = {"build-dev-artifact": "macos-15", "ui-smoke-disabled": "ubuntu-latest",
          "build-macos": "macos-15", "unit-tests-hosted": "macos-15", "unit-tests-macos-26": "macos-26",
          "release-flavor": "macos-15"}
for wf in docs.values():
    for job_id, job in wf["jobs"].items():
        if job_id in HOSTED:
            labels = structure.labels_of(job)
            assert labels == [HOSTED[job_id]], (job_id, labels)
print("✓ 通则：各 job 落在预期的托管镜像上")

# ---------- ui-smoke.yml：接线 ----------
build_job = ui["jobs"]["build-dev-artifact"]
smoke_job = ui["jobs"]["remote-ui-smoke"]
assert build_job.get("outputs", {}).get("artifact") == "${{ steps.package.outputs.artifact }}", build_job.get("outputs")
assert step(build_job, "Package artifact").get("id") == "package"
assert "vars.UI_SMOKE_ENABLED == 'true'" in str(smoke_job.get("if")), smoke_job.get("if")
assert not any("局域网交给测试机" in (s.get("name") or "") for s in build_job["steps"]), "scp 步骤应该已经删掉"
uploads = [s for s in build_job["steps"] if s.get("uses", "").startswith("actions/upload-artifact")]
assert len(uploads) == 1, "构建 job 必须把 Dev 包上传成 Actions 产物（测试机只从这里拿）"
downloads = [s for s in smoke_job["steps"] if s.get("uses", "").startswith("actions/download-artifact")]
assert len(downloads) == 1 and downloads[0].get("if") == "steps.fetch.outputs.source != 'lan'", downloads
print("✓ ui-smoke：job 输出 ← package 步骤；产物只经 Actions 交给测试机；下载步骤带回退条件；冒烟 job 由 UI_SMOKE_ENABLED 开关")

tmp = Path(tempfile.mkdtemp(prefix="qn-handoff-"))
fake_home = tmp / "home"                      # 冒充测试机的 HOME
fake_home.mkdir()
env = dict(os.environ,
           GITHUB_SHA="0123456789abcdef0123456789abcdef01234567",
           GITHUB_ENV=str(tmp / "github_env.txt"), GITHUB_OUTPUT=str(tmp / "github_output.txt"),
           RUNNER_TEMP=str(tmp / "runner_temp"), HOME=str(fake_home))
for name in ("github_env.txt", "github_output.txt"):
    (tmp / name).write_text("")
(tmp / "runner_temp").mkdir()

# 冒充构建 job 的工作区：一个假的 "Quite Note Dev.app"
work = tmp / "work"
(work / "Quite Note Dev.app" / "Contents" / "MacOS").mkdir(parents=True)
(work / "Quite Note Dev.app" / "Contents" / "MacOS" / "QuiteNoteDev").write_text("#!/bin/sh\necho fake\n")

sh(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step(build_job, "Package artifact")["run"]], work, env)
github_env = dict(l.split("=", 1) for l in (tmp / "github_env.txt").read_text().splitlines() if "=" in l)
github_out = dict(l.split("=", 1) for l in (tmp / "github_output.txt").read_text().splitlines() if "=" in l)
artifact = f"QuiteNoteDev-{env['GITHUB_SHA'][:8]}-universal.zip"
assert github_env["UI_ARTIFACT"] == artifact and github_out["artifact"] == artifact, (github_env, github_out)
assert (work / artifact).is_file() and (work / f"{artifact}.sha256").is_file()
env["UI_ARTIFACT"] = github_env["UI_ARTIFACT"]
print("✓ Package artifact：产出 zip + sha256，并写了 GITHUB_ENV 和 job 输出")

# 冒烟 job 取产物：现在没有构建机经局域网拷过来的副本 → source=github，由 actions/download-artifact 接手
fetch_step = step(smoke_job, "取产物")
fetch_env = dict(env, ARTIFACT_NAME=artifact, GITHUB_OUTPUT=str(tmp / "fetch_output.txt"))
(tmp / "fetch_output.txt").write_text("")
out = sh(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", fetch_step["run"]], tmp, fetch_env).stdout
fetch_out = dict(l.split("=", 1) for l in (tmp / "fetch_output.txt").read_text().splitlines() if "=" in l)
assert fetch_out.get("source") == "github" and "改从 GitHub 下载" in out, (fetch_out, out)
print("✓ 冒烟 job 取产物：没有局域网副本时 source=github，由 actions/download-artifact 接手")

# download-artifact 把包放进 RUNNER_TEMP/ui-artifact（上一步的 mkdir -p 已经建好）之后，Verify artifact 原样执行
shutil.copy(work / artifact, tmp / "runner_temp" / "ui-artifact" / artifact)
shutil.copy(work / f"{artifact}.sha256", tmp / "runner_temp" / "ui-artifact" / f"{artifact}.sha256")
verify = sh(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step(smoke_job, "Verify artifact")["run"]], tmp, env)
assert f"{artifact}: OK" in verify.stdout, verify.stdout
print("✓ Verify artifact：对真实产出的校验通过")

# 保留的分支：哪天又在局域网里交接，测试机上有副本就用副本
lan_dir = fake_home / "QuitenoteUITest" / "artifacts"
lan_dir.mkdir(parents=True)
shutil.copy(work / artifact, lan_dir / artifact)
shutil.copy(work / f"{artifact}.sha256", lan_dir / f"{artifact}.sha256")
(tmp / "fetch_output.txt").write_text("")
sh(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", fetch_step["run"]], tmp, fetch_env)
fetch_out = dict(l.split("=", 1) for l in (tmp / "fetch_output.txt").read_text().splitlines() if "=" in l)
assert fetch_out.get("source") == "lan", fetch_out
print("✓ 保留的分支：局域网里有副本时 source=lan")

# build-macos.yml：fork 的 PR 不跑；ImageMagick 守卫（本机已装，应直接跳过 brew）
assert "github.event.pull_request.head.repo.full_name == github.repository" in str(build["jobs"]["build-macos"].get("if"))
out = sh(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step(build["jobs"]["build-macos"], "安装ImageMagick（用于图标转换）")["run"]], tmp, env).stdout
assert "已安装" in out, out
assert "构建Release版本" not in [s.get("name") for s in build["jobs"]["build-macos"]["steps"]], "重复的预构建步骤应已删除"
print("✓ build-macos：跑在托管 macos-15，fork 的 PR 不跑；ImageMagick 守卫生效（本机已装，未碰 brew）")

# test.yml：不再还原 .build 缓存，单测命令里没有开发机上的路径
for job_id in ("unit-tests-hosted", "unit-tests-macos-26", "release-flavor"):
    names = [s.get("name") or s.get("uses") for s in tests["jobs"][job_id]["steps"]]
    assert not any((n or "").startswith("actions/cache") for n in names), (job_id, names)
text = yaml.dump(tests, allow_unicode=True)
assert "/Users/xuyingzhou" not in text, "test.yml 里还有开发机上的路径"
assert "LEGACY_CI_SDK" in step(tests["jobs"]["unit-tests-hosted"], "运行全部单元测试（与 release.yml 同一条命令）")["run"]
assert "LEGACY_CI_SDK" not in step(tests["jobs"]["unit-tests-macos-26"], "运行全部单元测试（macOS 26 SDK，语音路径按真实 API 编译）")["run"], \
    "macos-26 的单测要按真实 API 编语音路径，不能带 LEGACY_CI_SDK"
# 商店版风味并进了 unit-tests-hosted（少一个 macOS job：托管的 arm64 runner 容量紧张，
# 一个 PR 同时排 6 个 macOS job 时有的一直拿不到 runner）。step() 找不到会直接退出
app_store = step(tests["jobs"]["unit-tests-hosted"], "编译并跑单测（-D APP_STORE，不上传）")
assert "ci_app_store_flavor.sh" in app_store["run"] and "$RUNNER_TEMP" in app_store["run"], app_store
assert "app-store-flavor" not in tests["jobs"], "商店版风味应该并进 unit-tests-hosted，不再单独占一个 macOS job"
print("✓ test.yml：没有 actions/cache 和开发机路径；macos-15 带 LEGACY_CI_SDK、macos-26 不带；商店版风味并进了 unit-tests-hosted")

shutil.rmtree(tmp)
print("全部通过")

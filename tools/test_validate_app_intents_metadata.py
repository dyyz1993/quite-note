#!/usr/bin/env python3
"""tools/build_app_intents_metadata.sh「找中间产物」那一段的自测：临时目录造各种布局的样本，好样本过、已知坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_app_intents_metadata.py' -v

只跑脚本的查找阶段（QN_INTENTS_DISCOVERY_ONLY=1，找到就打印并退出），所以不需要 Xcode、不编译、几秒跑完；
真正跑 appintentsmetadataprocessor 的那一段由 CI 的各个构建 job 覆盖（Dev 包 / 商店版风味 / 托管 macos-15 上的发版风味）。

为什么要按「*.swiftconstvalues 在哪」找而不是认目录名：2026-12-05 发 1.10.0，脚本按开发机 Xcode 的
`QuiteNote-p.build` 找，GitHub 托管 macos-15 上同一层目录没有这个后缀，发版构建直接终止（run 47535974012）。

为什么还要按文件名认「是不是 App 模块的」：测试 target 的中间产物和 App 模块在同一个 QuiteNote.build/<配置>/ 下面，
2026-12-06 商店版风味 job（run 47559393119）增量编译后最新的 const-vals 在测试 target 那边，被「取最新」选中，
里面没有任何 App Intents 符号，job 直接红。坏样本见 test_test_target_constvals_newest_are_not_ours。
"""
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "build_app_intents_metadata.sh"


def touch(path: Path, mtime=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("", encoding="utf-8")
    if mtime is not None:
        os.utime(path, (mtime, mtime))


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name) / "repo"
        self.root.mkdir()
        self.build = self.root / ".build"

    def constvals(self, relative, mtime=None, source=True):
        """在 .build/<relative>/<arch>/ 下放一个假的 *.swiftconstvalues，返回它的完整路径。

        source=True：同时在 Sources/QuiteNote 下放一个同名的源文件——编译器按源文件名给 const-vals 命名
        （QuickEntryIntents.swift → QuickEntryIntents.swiftconstvalues），脚本靠这个认「是不是 App 模块的」。
        测试 target / 别的模块的样本传 source=False。
        """
        path = self.build / relative
        touch(path, mtime)
        if source:
            stem = path.name.removesuffix(".swiftconstvalues")
            touch(self.root / "Sources/QuiteNote" / (stem if stem.endswith(".swift") else stem + ".swift"))
        return path

    def discover(self, archs, config="Release", search_root=None):
        env = dict(os.environ, QN_INTENTS_DISCOVERY_ONLY="1", QN_INTENTS_BUILD_CONFIG=config)
        env.pop("QN_INTENTS_SEARCH_ROOT", None)
        if search_root:
            env["QN_INTENTS_SEARCH_ROOT"] = str(search_root)
        return subprocess.run(
            ["bash", str(SCRIPT), str(self.root), str(self.root / "QuiteNote.app/Contents"), *archs],
            env=env, capture_output=True, text=True)

    def fields(self, run):
        self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
        return dict(line.split("=", 1) for line in run.stdout.strip().splitlines())

    def test_dev_machine_layout_quitenote_p_build(self):
        base = "out/Intermediates.noindex/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal"
        self.constvals(f"{base}/arm64/QuickEntryIntents.swiftconstvalues")
        self.constvals(f"{base}/x86_64/QuickEntryIntents.swiftconstvalues")
        got = self.fields(self.discover(["arm64", "x86_64"]))
        self.assertEqual(got["objects_dir"], str(self.build / base))
        self.assertEqual(got["arch_dir"], str(self.build / base / "arm64"))
        self.assertEqual(got["arch"], "arm64")

    def test_hosted_runner_layout_without_the_p_suffix(self):
        # 2026-12-05 发版失败的实物：同一层目录没有 -p 这类后缀。按目录名找的旧版本在这个样本上失败
        base = "apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNote.build/Objects-normal"
        self.constvals(f"{base}/arm64/QuickEntryIntents.swiftconstvalues")
        self.constvals(f"{base}/x86_64/QuickEntryIntents.swiftconstvalues")
        got = self.fields(self.discover(["x86_64", "arm64"]))
        self.assertEqual(got["objects_dir"], str(self.build / base))
        self.assertEqual(got["arch"], "x86_64")          # 清单里第一个有产物的架构

    def test_first_arch_without_objects_is_skipped(self):
        base = "apple/Intermediates.noindex/QuiteNote.build/Release/Whatever.build/Objects-normal"
        self.constvals(f"{base}/x86_64/A.swiftconstvalues")
        self.assertEqual(self.fields(self.discover(["arm64", "x86_64"]))["arch"], "x86_64")
        (self.build / base / "arm64").mkdir()             # 目录在但里面没有 const-vals：同样跳过
        self.assertEqual(self.fields(self.discover(["arm64", "x86_64"]))["arch"], "x86_64")

    def test_single_arch_layout_without_an_arch_level(self):
        base = "arm64-apple-macosx/release/QuiteNote.build/Release/QuiteNote.build/Objects-normal"
        self.constvals(f"{base}/A.swiftconstvalues")
        got = self.fields(self.discover(["arm64"]))
        self.assertEqual(got["arch_dir"], str(self.build / base))
        self.assertEqual(got["arch"], "arm64")
        # 给了两个架构却说不出文件属于哪个：不猜
        run = self.discover(["arm64", "x86_64"])
        self.assertEqual(run.returncode, 1)
        self.assertIn("没有这些架构", run.stderr)

    def test_no_constvals_at_all(self):
        run = self.discover(["arm64", "x86_64"])
        self.assertEqual(run.returncode, 1)
        self.assertIn("找不到 QuiteNote.build/Release/", run.stderr)
        self.assertIn(str(self.build), run.stderr)

    def test_config_must_match(self):
        base = "out/Intermediates.noindex/QuiteNote.build/Debug/QuiteNote-p.build/Objects-normal"
        self.constvals(f"{base}/arm64/A.swiftconstvalues")
        run = self.discover(["arm64"], config="Release")   # 商店版风味传 Debug；这里反过来验证配置目录是硬条件
        self.assertEqual(run.returncode, 1)
        self.assertIn("QuiteNote.build/Debug/", self.fields(self.discover(["arm64"], config="Debug"))["objects_dir"])

    def test_other_targets_constvals_are_not_ours(self):
        for target in ("QuiteNoteCoreService", "QuiteNoteSharedStorage"):
            self.constvals(f"out/Intermediates.noindex/{target}.build/Release/{target}-p.build/Objects-normal/arm64/A.swiftconstvalues",
                           source=False)
        run = self.discover(["arm64"])
        self.assertEqual(run.returncode, 1)
        self.assertIn("找不到 QuiteNote.build/Release/", run.stderr)

    def test_test_target_constvals_newest_are_not_ours(self):
        # 2026-12-06 run 47559393119 的实物：测试 target 的中间产物和 App 模块在同一个 QuiteNote.build/<配置>/ 下面
        # （…/QuiteNote.build/Debug/QuiteNoteTests-p.build/…），增量编译后它的 const-vals 最新。
        # 只按路径筛 + 取最新的旧脚本在这个样本上选中了测试 target 的目录（79 个 const-vals，没有一个 App Intents 符号）
        app = "out/Intermediates.noindex/QuiteNote.build/Debug/QuiteNote-30585AB7C660E7A7-testable-t.build/Objects-normal/arm64/ServicesMenuStatus.swiftconstvalues"
        tests = "out/Intermediates.noindex/QuiteNote.build/Debug/QuiteNoteTests-p.build/Objects-normal/arm64/ServicesMenuStatusTests.swiftconstvalues"
        self.constvals(app, mtime=1_000_000)
        self.constvals(tests, mtime=2_000_000, source=False)
        got = self.fields(self.discover(["arm64"], config="Debug"))
        self.assertEqual(got["objects_dir"], str((self.build / app).parent.parent))
        self.assertEqual(got["arch_dir"], str((self.build / app).parent))

    def test_release_whole_module_constvals_are_named_after_the_module(self):
        # 整模块优化（Release：Dev 包 / 发版包）只有一份 const-vals，按模块名命名而不是按源文件——
        # 2026-12-06 在开发机 .build/out 的中间产物里核对（QuiteNote-primary.swiftconstvalues）。
        # 只认源文件名的那一版脚本在这个样本上会说「没有一个是 App 模块的」，把 Dev 包和发版构建一起弄坏
        hosted = "apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNote.build/Objects-normal/x86_64/QuiteNote-primary.swiftconstvalues"
        self.constvals(hosted, source=False)
        got = self.fields(self.discover(["x86_64", "arm64"]))
        self.assertEqual(got["objects_dir"], str((self.build / hosted).parent.parent))
        self.assertEqual(got["arch"], "x86_64")
        dev = "out/Intermediates.noindex/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal/arm64/QuiteNote-primary.swiftconstvalues"
        (self.build / hosted).unlink()
        self.constvals(dev, source=False)
        self.assertIn("QuiteNote-p.build", self.fields(self.discover(["arm64"]))["objects_dir"])

    def test_release_test_target_primary_constvals_newest_are_not_ours(self):
        # 整模块优化下测试 target 的那份叫 QuiteNoteTests-primary：模块名差一个 Tests，不能当成 App 模块的
        app = "out/Intermediates.noindex/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal/arm64/QuiteNote-primary.swiftconstvalues"
        tests = "out/Intermediates.noindex/QuiteNote.build/Release/QuiteNoteTests-p.build/Objects-normal/arm64/QuiteNoteTests-primary.swiftconstvalues"
        self.constvals(app, mtime=1_000_000, source=False)
        self.constvals(tests, mtime=2_000_000, source=False)
        got = self.fields(self.discover(["arm64"]))
        self.assertEqual(got["objects_dir"], str((self.build / app).parent.parent))

    def test_hosted_runner_whole_module_constvals_are_named_master(self):
        # 2026-12-06 托管 macos-15 的实物（run 47562971801 失败日志里打出来的）：
        # 同一个 Release 构建，开发机叫 QuiteNote-primary，托管机叫 QuiteNote-master。
        # 只认 -primary 的那一版脚本在这个样本上让发版构建终止
        hosted = "apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNote.build/Objects-normal/x86_64/QuiteNote-master.swiftconstvalues"
        self.constvals(hosted, source=False)
        got = self.fields(self.discover(["x86_64", "arm64"]))
        self.assertEqual(got["objects_dir"], str((self.build / hosted).parent.parent))
        self.assertTrue(got["sample"].endswith("/QuiteNote-master.swiftconstvalues"))
        # 整模块优化下的测试 target：QuiteNoteTests-master，不认
        (self.build / hosted).unlink()
        tests = "apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNoteTests.build/Objects-normal/x86_64/QuiteNoteTests-master.swiftconstvalues"
        self.constvals(tests, source=False)
        run = self.discover(["x86_64"])
        self.assertEqual(run.returncode, 1)
        self.assertIn("QuiteNoteTests-master.swiftconstvalues", run.stderr)

    def test_whole_module_constvals_named_after_the_module_alone(self):
        # 整模块优化的那份还有一种写法：直接叫 <模块名>.swiftconstvalues（别的 Swift 版本）；同样按模块名认
        hosted = "apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNote.build/Objects-normal/x86_64/QuiteNote.swiftconstvalues"
        self.constvals(hosted, source=False)
        got = self.fields(self.discover(["x86_64"]))
        self.assertEqual(got["objects_dir"], str((self.build / hosted).parent.parent))
        self.assertTrue(got["sample"].endswith("/QuiteNote.swiftconstvalues"))

    def test_only_test_target_constvals_fails_with_a_hint(self):
        tests = "out/Intermediates.noindex/QuiteNote.build/Debug/QuiteNoteTests-p.build/Objects-normal/arm64/ServicesMenuStatusTests.swiftconstvalues"
        self.constvals(tests, source=False)
        run = self.discover(["arm64"], config="Debug")
        self.assertEqual(run.returncode, 1)
        self.assertIn("QuiteNote-primary", run.stderr)
        self.assertIn("ServicesMenuStatusTests.swiftconstvalues", run.stderr)     # 把看到的名字报出来
        self.assertIn("共 1 份", run.stderr)

    def test_layout_change_without_objects_normal_fails_loudly(self):
        self.constvals("x/QuiteNote.build/Release/QuiteNote.build/Objects-weird/arm64/A.swiftconstvalues")
        run = self.discover(["arm64"])
        self.assertEqual(run.returncode, 1)
        self.assertIn("布局又变了", run.stderr)
        self.assertIn("Objects-weird/arm64/A.swiftconstvalues", run.stderr)

    def test_newest_build_wins_when_several_scratch_dirs_exist(self):
        old = self.constvals("apple/Intermediates.noindex/QuiteNote.build/Release/QuiteNote.build/Objects-normal/arm64/Old.swiftconstvalues",
                             mtime=1_000_000)
        new = self.constvals("zz-out/Intermediates.noindex/QuiteNote.build/Release/QuiteNote-p.build/Objects-normal/arm64/New.swiftconstvalues",
                             mtime=2_000_000)
        # 路径排序时 apple 在 zz-out 前面：按排序会捡到旧的那份；必须按修改时间取新的
        self.assertLess(str(old), str(new))
        got = self.fields(self.discover(["arm64"]))
        self.assertEqual(got["objects_dir"], str(new.parent.parent))

    def test_search_root_env_points_somewhere_else(self):
        elsewhere = Path(self.temp.name) / "scratch/out/Intermediates.noindex/QuiteNote.build/Debug/QuiteNote-p.build/Objects-normal"
        touch(elsewhere / "arm64/A.swiftconstvalues")
        touch(self.root / "Sources/QuiteNote/A.swift")          # 文件名要对应 App 模块的源文件才算数
        got = self.fields(self.discover(["arm64"], config="Debug", search_root=elsewhere.parents[5]))
        self.assertEqual(got["arch_dir"], str(elsewhere / "arm64"))

    def test_no_archs_given(self):
        run = self.discover([])
        self.assertEqual(run.returncode, 1)
        self.assertIn("没给架构", run.stdout)


if __name__ == "__main__":
    unittest.main()

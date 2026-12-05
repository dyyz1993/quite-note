#!/usr/bin/env python3
"""tools/validate_edition_guards.py 的自测：用临时目录造样本，证明好样本过、坏样本红。

    python3 -m unittest discover -s tools -p 'test_validate_edition_guards.py' -v
"""
import importlib.util
import tempfile
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "validate_edition_guards", Path(__file__).resolve().parent / "validate_edition_guards.py")
guards = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guards)

ALLOWED = "Sources/QuiteNote/App/AppEdition.swift"
OTHER_ALLOWED = "Sources/QuiteNote/App/MainApp.swift"
PLAIN = "Sources/QuiteNote/QuickEntry/QuickEntryService.swift"
PLAIN2 = "Sources/QuiteNote/UI/SomeView.swift"


def write(root: Path, rel: str, text: str = "") -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


class EditionGuardsTest(unittest.TestCase):

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="qn-edition-guards-")
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def scan(self):
        return guards.scan(self.root)

    def test_empty_tree_passes(self):
        (self.root / "Sources").mkdir()
        self.assertEqual(self.scan(), [])

    def test_allowlisted_file_passes(self):
        write(self.root, ALLOWED, "#if APP_STORE\nreturn .appStore\n#else\nreturn .direct\n#endif\n")
        write(self.root, OTHER_ALLOWED, "    #if !APP_STORE\nfoo()\n#endif\n")
        self.assertEqual(self.scan(), [])

    def test_plain_mention_in_comment_or_string_is_not_a_violation(self):
        write(self.root, PLAIN, "\n".join([
            "// 以前这里写 #if APP_STORE，现在问能力表",
            "/// !APP_STORE 只是注释",
            "let s = \"-D APP_STORE\"",
            "let flag = \"#if APP_STORE || FOO\"",   # 字符串不是 #if 行",
            "x // #if APP_STORE",
        ]))
        self.assertEqual(self.scan(), [])

    def test_bare_directive_outside_allowlist_fails_with_file_and_line(self):
        write(self.root, PLAIN, "a\n    #if APP_STORE\nb\n#endif\n")
        hits = self.scan()
        self.assertEqual([(h[0], h[1]) for h in hits], [(PLAIN, 2)])

    def test_negated_directive_outside_allowlist_fails(self):
        write(self.root, PLAIN, "#if !APP_STORE\n#endif\n")
        self.assertEqual([(h[0], h[1]) for h in self.scan()], [(PLAIN, 1)])

    def test_combined_condition_fails(self):
        for condition in ("APP_STORE || FOO", "FOO && APP_STORE", "!DEBUG && !APP_STORE", "FOO || APP_STORE || BAR"):
            with self.subTest(condition=condition):
                path = write(self.root, PLAIN, f"#if {condition}\n#endif\n")
                hits = self.scan()
                self.assertEqual([(h[0], h[1]) for h in hits], [(PLAIN, 1)])
                path.unlink()

    def test_lookalike_identifier_is_not_a_violation(self):
        # APP_STORE_EXTRA 是另一个标识符，不是 APP_STORE
        write(self.root, PLAIN, "#if APP_STORE_EXTRA\n#endif\n")
        self.assertEqual(self.scan(), [])

    def test_spaced_directive_is_caught(self):
        write(self.root, PLAIN, "#  if APP_STORE\n#endif\n")
        self.assertEqual(len(self.scan()), 1)

    def test_commented_out_directive_is_not_a_violation(self):
        write(self.root, PLAIN, "// #if APP_STORE\n/* #if APP_STORE */\n")
        self.assertEqual(self.scan(), [])

    def test_multiple_files_and_lines_are_all_reported(self):
        write(self.root, PLAIN, "#if APP_STORE\nx\n#endif\n#if !APP_STORE\n#endif\n")
        write(self.root, PLAIN2, "a\nb\n  #if APP_STORE\n")
        hits = self.scan()
        self.assertEqual([(h[0], h[1]) for h in hits], [(PLAIN, 1), (PLAIN, 4), (PLAIN2, 3)])

    def test_non_swift_files_are_ignored(self):
        write(self.root, "Sources/QuiteNote/Foo.py", "#if APP_STORE\n")
        write(self.root, "Tests/QuiteNoteTests/Foo.swift", "#if APP_STORE\n")
        self.assertEqual(self.scan(), [])

    def test_cli_exit_codes(self):
        import subprocess, sys
        script = str(Path(guards.__file__))
        (self.root / "Sources").mkdir()
        ok = subprocess.run([sys.executable, script, str(self.root)], capture_output=True, text=True)
        self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
        self.assertIn("版本开关护栏", ok.stdout)
        write(self.root, PLAIN, "a\n#if APP_STORE\n")
        bad = subprocess.run([sys.executable, script, str(self.root)], capture_output=True, text=True)
        self.assertEqual(bad.returncode, 1, bad.stdout)
        self.assertIn(f"{PLAIN}:2", bad.stdout, "输出要带 文件:行号")
        self.assertIn("AppEdition", bad.stdout, "提示语要指向能力表")

    def test_removing_a_file_from_allowlist_makes_it_fail(self):
        write(self.root, OTHER_ALLOWED, "#if APP_STORE\n#endif\n")
        narrowed = guards.ALLOWLIST - {OTHER_ALLOWED}
        self.assertEqual([(h[0], h[1]) for h in guards.scan(self.root, allowlist=narrowed)],
                         [(OTHER_ALLOWED, 1)])


if __name__ == "__main__":
    unittest.main()

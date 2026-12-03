"""prune_evidence_artifacts 的单元测试：纯标准库，无第三方依赖。

    python3 -m unittest discover -s tools/ui-smoke -p 'test_prune_evidence.py' -v
"""
import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent


def load_module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / filename)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


prune = load_module("prune_evidence_artifacts", "prune_evidence_artifacts.py")


def artifact(artifact_id, name, created_at, expired=False):
    return {"id": artifact_id, "name": name, "created_at": created_at,
            "expired": expired, "size_in_bytes": 100}


class SelectPruneTests(unittest.TestCase):
    def test_keeps_latest_n_and_prunes_the_rest(self):
        arts = [
            artifact(1, "QuiteNoteUI-a", "2026-12-01T00:00:00Z"),
            artifact(3, "QuiteNoteUI-c", "2026-12-03T00:00:00Z"),
            artifact(2, "QuiteNoteUI-b", "2026-12-02T00:00:00Z"),
        ]
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 2, "QuiteNoteUI-")], [1])
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 0, "QuiteNoteUI-")], [3, 2, 1])
        self.assertEqual(prune.select_prune(arts, 5, "QuiteNoteUI-"), [])

    def test_ignores_artifacts_with_other_names(self):
        arts = [
            artifact(1, "QuiteNoteDev-abc-universal.zip", "2026-11-01T00:00:00Z"),
            artifact(2, "QuiteNoteUI-a", "2026-12-01T00:00:00Z"),
        ]
        # Dev 安装包不算名额：留 1 份就是这一份证据，没有要删的
        self.assertEqual(prune.select_prune(arts, 1, "QuiteNoteUI-"), [])

    def test_expired_do_not_count_and_are_not_pruned(self):
        arts = [
            artifact(1, "QuiteNoteUI-old", "2026-12-01T00:00:00Z", expired=True),
            artifact(2, "QuiteNoteUI-mid", "2026-12-02T00:00:00Z"),
            artifact(3, "QuiteNoteUI-new", "2026-12-03T00:00:00Z"),
        ]
        self.assertEqual(prune.select_prune(arts, 2, "QuiteNoteUI-"), [])
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 1, "QuiteNoteUI-")], [2])

    def test_same_timestamp_breaks_ties_by_id(self):
        arts = [
            artifact(7, "QuiteNoteUI-x", "2026-12-03T00:00:00Z"),
            artifact(9, "QuiteNoteUI-y", "2026-12-03T00:00:00Z"),
        ]
        # 同一秒的两份，id 大的是后上传的，算"最近"
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 1, "QuiteNoteUI-")], [7])

    def test_input_order_does_not_matter(self):
        arts = [artifact(i, f"QuiteNoteUI-{i}", f"2026-12-{i:02d}T00:00:00Z") for i in range(1, 9)]
        reversed_result = prune.select_prune(list(reversed(arts)), 3, "QuiteNoteUI-")
        self.assertEqual(reversed_result, prune.select_prune(arts, 3, "QuiteNoteUI-"))
        self.assertEqual([a["id"] for a in reversed_result], [5, 4, 3, 2, 1])

    def test_negative_keep_is_rejected(self):
        with self.assertRaises(ValueError):
            prune.select_prune([], -1, "QuiteNoteUI-")

    def test_tagged_release_neither_counts_nor_is_pruned(self):
        release = "c96b7d5f20e11c0b491e61e9506911bf1fa869fe"
        arts = [
            artifact(1, f"QuiteNoteUI-{release}", "2026-12-02T23:47:26Z"),
            artifact(2, "QuiteNoteUI-" + "0" * 40, "2026-12-03T00:46:31Z"),
            artifact(3, "QuiteNoteUI-" + "1" * 40, "2026-12-03T00:58:24Z"),
        ]
        # 发版轮（提交上打着 tag）不占名额：留 1 份 = 日常里最新的那份，发版那份不会被删
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 1, "QuiteNoteUI-", {release})], [2])
        # 同一批产物，提交没打 tag 时它就是普通的一份（要删的按从新到旧排）
        self.assertEqual([a["id"] for a in prune.select_prune(arts, 1, "QuiteNoteUI-")], [2, 1])

    def test_commit_sha_of_only_accepts_prefix_plus_40_lowercase_hex(self):
        self.assertEqual(prune.commit_sha_of("QuiteNoteUI-" + "ab" * 20, "QuiteNoteUI-"), "ab" * 20)
        self.assertIsNone(prune.commit_sha_of("QuiteNoteUI-a", "QuiteNoteUI-"))
        self.assertIsNone(prune.commit_sha_of("QuiteNoteDev-ab-universal.zip", "QuiteNoteUI-"))


if __name__ == "__main__":
    unittest.main()

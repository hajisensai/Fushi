"""Regression tests for fast PR package selection."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from ci_package_selection import GROUPS, file_readers, group, runnable, select


class SelectionTest(unittest.TestCase):
    def setUp(self):
        self.graph = {
            "roots": ["core", "consumer", "other", "tests"],
            "packages": [
                {"name": "tests", "dependencies": [], "devDependencies": ["consumer"]},
                {"name": "consumer", "dependencies": ["core"]},
                {"name": "other", "dependencies": []},
                {"name": "core", "dependencies": []},
            ],
        }

    def test_reverse_closure_includes_dev_dependencies(self):
        self.assertEqual(select(self.graph, {"core"}), "consumer core tests")
        self.assertEqual(select(self.graph, {"other", "tests"}), "other tests")

    def test_full_or_incomplete_input(self):
        for changed in (set(), {"standalone"}, {"core", "deleted"}):
            self.assertEqual(select(self.graph, changed), "*")
        self.graph["packages"].pop()
        self.assertEqual(select(self.graph, {"tests"}), "*")

    def test_missing_edge_is_not_a_leaf(self):
        self.graph["packages"][0]["dependencies"].append("missing")
        self.assertEqual(select(self.graph, {"core"}), "*")

    def test_cross_package_files_and_directory_scans(self):
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp)
            tests = package / "test"
            tests.mkdir()
            cases = {
                "source": "File('../engine/lib/input.dart')",
                "fixture": "File('../engine/test/fixtures/frame.avif')",
                "scan": "Directory(p.join(root, 'packages')).listSync()",
                "unrelated": "File('local.txt')",
            }
            for name, source in cases.items():
                (tests / (name + "_test.dart")).write_text(source, encoding="utf8")
            self.assertEqual(file_readers(package, {"engine"}).splitlines(), [
                "test/fixture_test.dart", "test/scan_test.dart", "test/source_test.dart",
            ])
            self.assertEqual(file_readers(package, {"other"}), "test/scan_test.dart")
            (tests / "helper.dart").write_text("File('../engine/shared')", encoding="utf8")
            self.assertEqual(file_readers(package, {"engine"}), "*")

    def test_groups_cover_every_package_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, tests in {"a": 1, "b": 3, "c": 2, "d": 1, "vendored": 9, "bare": 0}.items():
                (root / name).mkdir()
                for i in range(tests):
                    (root / name / "test" / "deep").mkdir(parents=True, exist_ok=True)
                    (root / name / "test" / "deep" / f"{i}_test.dart").touch()
            found = {g: group(g, {"vendored"}, root) for g in GROUPS}
            self.assertEqual(found, {"largest": ["b"], "second": ["c"], "rest": ["a", "d"]})
            with self.assertRaises(SystemExit):
                group("rest", {"vendored", "a", "d"}, root)
            with self.assertRaises(SystemExit):
                group("other", set(), root)

    def test_workspace_readers_of_engine_inputs(self):
        packages = Path(__file__).resolve().parents[2] / "packages"
        for owner, suite in (
            ("fushi_core", "test/book_key_guard_test.dart"),
            ("fushi_cli", "test/bind_route_scope_guard_test.dart"),
            ("fushi_compute", "test/avif_animation_test.dart"),
        ):
            package = packages / owner
            self.assertTrue((package / suite).is_file(), suite)
            selection = file_readers(package, {"fushi_engine"})
            self.assertTrue(selection == "*" or suite in selection.splitlines(), suite)

    def test_no_runnable_target_falls_back_to_all(self):
        self.assertEqual(runnable("external", {"external"}), "*")
        with patch("ci_package_selection.Path.is_dir", return_value=False):
            self.assertEqual(runnable("consumer", set()), "*")


if __name__ == "__main__":
    unittest.main()

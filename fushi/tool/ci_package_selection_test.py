"""Regression tests for fast PR package selection."""
import unittest
from unittest.mock import patch

from ci_package_selection import runnable, select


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

    def test_no_runnable_target_falls_back_to_all(self):
        self.assertEqual(runnable("external", {"external"}), "*")
        with patch("ci_package_selection.Path.is_dir", return_value=False):
            self.assertEqual(runnable("consumer", set()), "*")


if __name__ == "__main__":
    unittest.main()

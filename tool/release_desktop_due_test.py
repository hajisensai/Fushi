#!/usr/bin/env python3
"""Unit tests for release_desktop_due.py. Run: python3 tool/release_desktop_due_test.py"""
import contextlib
import io
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_desktop_due as d


def run(ident, conclusion="failure", branch="develop", event="push"):
    return {"id": ident, "event": event, "head_branch": branch, "head_sha": f"c{ident}", "conclusion": conclusion}


BUILT = [{"name": "tests (1)", "conclusion": "failure"}, {"name": "desktop / windows / windows", "conclusion": "success"}]
SKIPPED = [{"name": "tests (1)", "conclusion": "success"}, {"name": "desktop", "conclusion": "skipped"}]


class DueTest(unittest.TestCase):
    def due(self, files, runs=None, jobs=None, status="ahead"):
        self.asked = []

        def api(path):
            self.asked.append(path)
            if "/workflows/release.yml/runs?" in path:
                return {"workflow_runs": [run(5)] if runs is None else runs}
            if m := re.search(r"/runs/(\d+)/jobs", path):
                return {"jobs": (jobs or {}).get(int(m[1]), BUILT)}
            return {"status": status, "files": [f if isinstance(f, dict) else {"filename": f} for f in files]}

        with contextlib.redirect_stdout(io.StringIO()):
            return d.due(api, "o/r", "develop", "c9", 9)

    def test_only_what_ships(self):
        self.assertFalse(self.due(["fushi/test/a_test.dart", "docs/x.md", "fushi/tool/sched/a.dart", "tool/bug.dart",
                                   "packages/fushi_server/lib/a.dart"]))
        for path in ("fushi/lib/main.dart", "native/fushi_p2p/src/lib.rs", ".github/workflows/_build-ios.yml"):
            self.assertTrue(self.due(["fushi/test/a_test.dart", path]), path)
        self.assertTrue(self.due([{"filename": "docs/a", "previous_filename": "fushi/lib/a.dart"}]))

    def test_counts_from_the_last_run_that_built_them(self):
        runs = [run(9), run(8, "cancelled"), run(7), run(6, branch="main"), run(5), run(4)]
        self.assertFalse(self.due(["docs/a"], runs, {7: SKIPPED}))
        self.assertIn("/compare/c5...c9", self.asked[-1])

    def test_doubt_builds(self):
        self.assertTrue(self.due([], runs=[]))
        self.assertTrue(self.due([], jobs={5: SKIPPED}))
        self.assertTrue(self.due([], status="diverged"))
        self.assertTrue(self.due(["docs/a"] * 300))
        with tempfile.TemporaryDirectory() as tmp:
            env = {"GITHUB_REPOSITORY": "o/r", "GITHUB_REF_NAME": "develop", "GITHUB_SHA": "c9", "GITHUB_RUN_ID": "9",
                   "GITHUB_OUTPUT": str(Path(tmp, "out"))}
            with mock.patch.dict(os.environ, env), mock.patch.object(d, "gh_api", side_effect=OSError("down")), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(d.main(), 0)
            self.assertEqual(Path(tmp, "out").read_text(), "due=true\n")


if __name__ == "__main__":
    unittest.main()

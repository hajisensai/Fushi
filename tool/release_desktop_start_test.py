#!/usr/bin/env python3
"""Unit tests for release_desktop_start.py. Run: python3 tool/release_desktop_start_test.py"""
import contextlib
import io
import os
from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_desktop_start as d


def run(ident, status="completed", conclusion="skipped", attempt=1, branch="develop", event="push"):
    return {"id": ident, "event": event, "head_branch": branch, "head_sha": f"c{ident}", "status": status,
            "conclusion": conclusion if status == "completed" else None, "run_attempt": attempt}


BUILT = run(5, conclusion="success", attempt=2)


class StartTest(unittest.TestCase):
    def start(self, *runs, files=("fushi/lib/main.dart",), status="ahead", later=None):
        """What is run again for c9. [later]: what the list says from the second question on."""
        self.compared, self.now, again, asked = [], 0.0, [], []

        def api(path):
            if "/compare/" in path:
                self.compared.append(path.split("/compare/")[1].split("?")[0])
                if status is None:
                    raise OSError("down")
                return {"status": status, "files": [f if isinstance(f, dict) else {"filename": f} for f in files]}
            self.assertIn("/workflows/release-desktop.yml/runs?event=push", path)
            asked.append(path)
            return {"workflow_runs": list(later if later is not None and len(asked) > 1 else runs)}

        def sleep(seconds):
            self.now += seconds

        with contextlib.redirect_stdout(io.StringIO()):
            did = d.start(api, again.append, "o/r", "develop", "c9", lambda: self.now, sleep)
        self.assertEqual(did, bool(again))
        return [path.split("/")[-2] for path in again]

    def test_runs_the_skipped_run_of_this_commit_again(self):
        self.assertEqual(self.start(run(10), run(9), run(8), BUILT), ["9"])

    def test_waits_until_that_run_is_there_and_over(self):
        self.assertEqual(self.start(BUILT, later=[run(9), BUILT]), ["9"])
        self.assertEqual(self.start(run(9, "queued"), BUILT, later=[run(9), BUILT]), ["9"])
        with self.assertRaises(RuntimeError):
            self.start(BUILT)
        self.assertLessEqual(self.now, d.WAIT_SECONDS + d.POLL_SECONDS)

    def test_what_builds_or_has_built_is_left_alone(self):
        for mine in (run(9, "in_progress", attempt=2), run(9, "pending", attempt=2), run(9, conclusion="success", attempt=2)):
            self.assertEqual(self.start(mine, BUILT), [])
        # release.yml run again: what was cancelled or red is tried again too.
        for conclusion in ("cancelled", "failure"):
            self.assertEqual(self.start(run(9, conclusion=conclusion, attempt=2), BUILT), ["9"])

    def test_only_what_ships(self):
        quiet = ["fushi/test/a_test.dart", "docs/x.md", "fushi/tool/sched/a.dart", "tool/bug.dart", "packages/fushi_server/lib/a.dart"]
        self.assertEqual(self.start(run(9), BUILT, files=quiet), [])
        for path in ("native/fushi_p2p/src/lib.rs", ".github/workflows/_build-ios.yml",
                     {"filename": "docs/a", "previous_filename": "fushi/lib/a.dart"}):
            self.assertEqual(self.start(run(9), BUILT, files=[*quiet, path]), ["9"], path)

    def test_counts_from_the_last_commit_that_was_built(self):
        # Replaced while waiting, never started, of another branch or event: none of them built anything.
        self.start(run(9), run(8, conclusion="cancelled", attempt=2), run(7), run(6, conclusion="success", branch="main"), BUILT)
        self.assertEqual(self.compared, ["c5...c9"])
        # One that is still at it counts, and so does one of the time before this script.
        self.start(run(9), run(8, "in_progress", attempt=2), BUILT)
        self.start(run(9), run(7, conclusion="failure"), BUILT)
        self.assertEqual(self.compared, ["c7...c9"])

    def test_doubt_builds(self):
        self.assertEqual(self.start(run(9)), ["9"])
        for status in ("diverged", None):
            self.assertEqual(self.start(run(9), BUILT, files=[], status=status), ["9"])
        self.assertEqual(self.start(run(9), BUILT, files=["docs/a"] * 300), ["9"])

    def test_trouble_does_not_stop_the_tests(self):
        env = {"GITHUB_REPOSITORY": "o/r", "GITHUB_REF_NAME": "develop", "GITHUB_SHA": "c9"}
        out = io.StringIO()
        with mock.patch.dict(os.environ, env), mock.patch.object(d, "gh_api", side_effect=OSError("down")), \
                contextlib.redirect_stdout(out):
            self.assertEqual(d.main(), 0)
        self.assertIn("::error title=Desktop builds::not started for c9", out.getvalue())


if __name__ == "__main__":
    unittest.main()

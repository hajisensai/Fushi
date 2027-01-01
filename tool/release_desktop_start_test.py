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
# Green, but without the gate: nothing went out.
UNPUBLISHED = (6, 7)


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
            if path.endswith("/jobs?per_page=100"):
                ident = int(path.split("/")[-2])
                return {"jobs": [{"name": "windows / windows", "conclusion": "success"},
                                 {"name": "publish", "conclusion": "skipped" if ident in UNPUBLISHED else "success"}]}
            self.assertIn("/workflows/release-desktop.yml/runs?event=push", path)
            asked.append(path)
            return {"workflow_runs": list(later if later is not None and len(asked) > 1 else runs)}

        def sleep(seconds):
            self.now += seconds

        with contextlib.redirect_stdout(io.StringIO()):
            did = d.start(api, lambda repo, r: again.append(r["id"]), "o/r", "develop", "c9", lambda: self.now, sleep)
        self.assertEqual(did, bool(again))
        return again

    def test_runs_the_skipped_run_of_this_commit_again(self):
        self.assertEqual(self.start(run(10), run(9), run(8), BUILT), [9])

    def test_waits_until_that_run_is_there_and_over(self):
        self.assertEqual(self.start(BUILT, later=[run(9), BUILT]), [9])
        self.assertEqual(self.start(run(9, "queued"), BUILT, later=[run(9), BUILT]), [9])
        with self.assertRaises(RuntimeError):
            self.start(BUILT)
        self.assertLessEqual(self.now, d.WAIT_SECONDS + d.POLL_SECONDS)

    def test_what_builds_or_has_built_is_left_alone(self):
        for mine in (run(9, "in_progress", attempt=2), run(9, "pending", attempt=2), run(9, conclusion="success", attempt=2)):
            self.assertEqual(self.start(mine, BUILT), [])
        # release.yml run again: what was cancelled or red is tried again too.
        for conclusion in ("cancelled", "failure"):
            self.assertEqual(self.start(run(9, conclusion=conclusion, attempt=2), BUILT), [9])

    def test_only_what_ships(self):
        quiet = ["fushi/test/a_test.dart", "docs/x.md", "fushi/tool/sched/a.dart", "tool/bug.dart", "packages/fushi_server/lib/a.dart"]
        self.assertEqual(self.start(run(9), BUILT, files=quiet), [])
        for path in ("native/fushi_p2p/src/lib.rs", ".github/workflows/_build-ios.yml",
                     {"filename": "docs/a", "previous_filename": "fushi/lib/a.dart"}):
            self.assertEqual(self.start(run(9), BUILT, files=[*quiet, path]), [9], path)

    def test_counts_from_the_last_commit_whose_packages_went_out(self):
        # Replaced while waiting, never started, still at it, red, of another branch: no package of theirs is out.
        for other in (run(8, conclusion="cancelled", attempt=2), run(8), run(8, "in_progress", attempt=2),
                      run(8, "pending", attempt=2), run(8, conclusion="failure", attempt=2),
                      run(8, conclusion="success", branch="main")):
            self.start(run(9), other, BUILT)
            self.assertEqual(self.compared, ["c5...c9"], other)
        self.start(run(9), run(8, conclusion="success", attempt=2), BUILT)
        self.assertEqual(self.compared, ["c8...c9"])

    def test_after_a_pause_counts_from_the_last_packages_before_it(self):
        # Paused: the runs of the pushes stay as they are, or were run again and skipped everything.
        self.assertEqual(self.start(run(9), run(8), run(7, attempt=2), BUILT,
                                    files=["fushi/test/a_test.dart", "fushi/lib/main.dart"]), [9])
        self.assertEqual(self.compared, ["c5...c9"])
        # A pause of more pushes than the list holds: nothing to compare with.
        self.assertEqual(self.start(run(9), run(8), run(7)), [9])

    def test_a_repair_of_the_tests_builds_what_the_red_commit_changed(self):
        # c7 changed the app and was built, but its tests were red. c9 repairs the tests and nothing else.
        self.assertEqual(self.start(run(9), run(7, conclusion="success"), BUILT,
                                    files=["fushi/test/a_test.dart", "fushi/lib/main.dart"]), [9])
        self.assertEqual(self.compared, ["c5...c9"])

    def test_doubt_builds(self):
        self.assertEqual(self.start(run(9)), [9])
        for status in ("diverged", None):
            self.assertEqual(self.start(run(9), BUILT, files=[], status=status), [9])
        self.assertEqual(self.start(run(9), BUILT, files=["docs/a"] * 300), [9])

    def main(self, **gh):
        env = {"GITHUB_REPOSITORY": "o/r", "GITHUB_REF_NAME": "develop", "GITHUB_SHA": "c9"}
        out = io.StringIO()
        with mock.patch.dict(os.environ, env), mock.patch.object(d, "gh_api", **gh) as api, contextlib.redirect_stdout(out):
            return d.main(), out.getvalue(), api

    def test_runs_it_again_through_the_api(self):
        code, _, api = self.main(side_effect=lambda path, method="GET": {"workflow_runs": [run(9)]} if method == "GET" else None)
        self.assertEqual(code, 0)
        api.assert_called_with("repos/o/r/actions/runs/9/rerun", "POST")

    def test_trouble_turns_the_job_red(self):
        code, said, _ = self.main(side_effect=OSError("down"))
        self.assertEqual(code, 1)
        self.assertIn("::error title=Desktop builds::not started for c9", said)

        def refused(path, method="GET"):
            if method == "POST":
                raise d.subprocess.CalledProcessError(1, "gh", stderr=b"HTTP 403")
            return {"workflow_runs": [run(9)]}
        code, said, _ = self.main(side_effect=refused)
        self.assertEqual(code, 1)
        self.assertIn("HTTP 403", said)


if __name__ == "__main__":
    unittest.main()

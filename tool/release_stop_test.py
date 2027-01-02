#!/usr/bin/env python3
"""Unit tests for release_stop.py. Run: python3 tool/release_stop_test.py"""
import contextlib
import io
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import release_stop as s  # noqa: E402

JOBS = [
    {"name": "tests (checks)", "conclusion": "failure", "html_url": "https://x/1",
     "steps": [{"name": "Analyze", "conclusion": "failure"}]},
    {"name": "tests (1)", "conclusion": "cancelled", "html_url": "https://x/2", "steps": []},
    {"name": "build (arm64-v8a)", "conclusion": None, "html_url": "https://x/3", "steps": []},
]


def desktop(run, **other):
    return {"id": run, "display_title": "Release beta", "head_sha": "M",
            "event": "workflow_dispatch", "status": "in_progress", **other}


def stopped(runs, title="Release beta"):
    """What was cancelled, in order, and what was printed."""
    done = []

    def api(path):
        if "/runs/5/jobs" in path:
            return {"total_count": len(JOBS), "jobs": JOBS}
        assert "release-desktop.yml/runs?head_sha=M&" in path, path
        return {"workflow_runs": runs}

    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        s.stop(api, done.append, "o/r", "M", 5, title)
    return done, out.getvalue()


class StopTest(unittest.TestCase):
    def test_names_the_red_and_cancels_both_halves_this_one_last(self):
        done, said = stopped([desktop(8)])
        self.assertEqual(done, [8, 5])
        self.assertIn("::error title=Release stopped::tests (checks): Analyze https://x/1", said)
        self.assertNotIn("tests (1)", said)

    def test_only_the_same_release_is_cancelled(self):
        for other in ({"display_title": "Merge pull request"}, {"display_title": "Release formal"},
                      {"head_sha": "N"}, {"event": "push"}, {"status": "completed"}):
            with self.subTest(other):
                self.assertEqual(stopped([desktop(8, **other)])[0], [5])
        self.assertEqual(stopped([desktop(8, display_title="")], title="")[0], [5])


if __name__ == "__main__":
    unittest.main()

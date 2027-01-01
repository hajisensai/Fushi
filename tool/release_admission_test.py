#!/usr/bin/env python3
"""Unit tests for release_admission.py. Run: python3 tool/release_admission_test.py"""
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_admission as a

SHA = "a" * 40


def run(status, conclusion=None, event="push", sha=SHA):
    return {"status": status, "conclusion": conclusion, "event": event, "head_sha": sha}


class AdmissionTest(unittest.TestCase):
    def setUp(self):
        self.now = 0.0

    def decide(self, *script, require_run=False):
        """script: (from second, runs or an exception)."""
        def api(path):
            self.assertIn(f"/actions/workflows/release.yml/runs?head_sha={SHA}", path)
            runs = [r for at, r in script if at <= self.now][-1]
            if isinstance(runs, Exception):
                raise runs
            return {"workflow_runs": runs}

        def sleep(seconds):
            self.now += seconds
        return a.decide(api, "o/r", SHA, require_run, clock=lambda: self.now, sleep=sleep)

    def test_a_run_that_has_started_or_ended_builds_at_once(self):
        for r in (run("in_progress"), run("completed", "success"), run("completed", "failure")):
            self.assertEqual(self.decide((0, [r])), "build")
            self.assertEqual(self.now, 0)

    def test_waits_while_it_is_queued_then_follows_it(self):
        self.assertEqual(self.decide((0, [run("pending")]), (1500, [run("queued")]), (2000, [run("in_progress")])), "build")
        self.assertGreaterEqual(self.now, 2000)

    def test_a_replaced_commit_is_not_built(self):
        self.assertEqual(self.decide((0, [run("pending")]), (600, [run("completed", "cancelled")])), "cancel")

    def test_a_second_attempt_after_a_cancel_counts(self):
        self.assertEqual(self.decide((0, [run("completed", "cancelled"), run("in_progress")])), "build")

    def test_no_run_is_believed_after_the_grace_period_only(self):
        self.assertEqual(self.decide((0, [])), "build")
        self.assertGreaterEqual(self.now, a.GRACE_SECONDS)
        self.now = 0.0
        self.assertEqual(self.decide((0, []), require_run=True), "cancel")
        self.now = 0.0
        self.assertEqual(self.decide((0, []), (60, [run("in_progress")]), require_run=True), "build")

    def test_other_runs_do_not_speak_for_the_push(self):
        others = [run("completed", "cancelled", event="workflow_dispatch"), run("completed", "cancelled", sha="b" * 40)]
        self.assertEqual(self.decide((0, others)), "build")

    def test_doubt_builds(self):
        self.assertEqual(self.decide((0, OSError("down"))), "build")
        self.assertEqual(self.decide((0, [{}])), "build")
        self.assertEqual(self.decide((0, [run("pending")])), "build")
        self.assertGreaterEqual(self.now, a.WAIT_SECONDS)


if __name__ == "__main__":
    unittest.main()

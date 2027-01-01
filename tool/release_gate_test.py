#!/usr/bin/env python3
"""Unit tests for release_gate.py. Run: python3 tool/release_gate_test.py"""
import contextlib
import io
import os
import sys
import unittest
from typing import Any, List, Optional

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import release_gate as g  # noqa: E402


class Clock:
    def __init__(self) -> None:
        self.now = 0.0

    def __call__(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.now += seconds


def api_of(clock: Clock, run_ends: Optional[float], green: bool, state: str = "success",
           asks_itself: bool = False) -> g.Api:
    """A release.yml run whose tests end at [run_ends] (None: there is none).

    [asks_itself]: the gate is a job of that run, which so does not end before it."""

    def api(path: str) -> Any:
        done = run_ends is not None and clock.now >= run_ends
        if "/actions/workflows/release.yml/runs?head_sha=abc" in path:
            runs: List[Any] = []
            if run_ends is not None:
                runs = [{"id": 1, "status": "completed" if done and not asks_itself else "in_progress"}]
            return {"workflow_runs": runs}
        if "/actions/runs/1/jobs" in path:
            seal = [{"name": "mark-publishable", "status": "completed",
                     "conclusion": "success" if green else "skipped"}]
            return {"jobs": [{"name": "desktop / release-gate", "status": "in_progress"}, *(seal if done else [])]}
        if "/commits/abc/status" in path:
            mine = [{"context": "release-gate", "state": state}] if green and done else []
            return {"statuses": [{"context": "gate", "state": "success"}, *mine]}
        raise AssertionError(path)

    return api


class ReleaseGateTest(unittest.TestCase):
    def ask(self, api: g.Api, clock: Clock) -> bool:
        with contextlib.redirect_stdout(io.StringIO()):
            return g.wait(api, "o/r", "abc", clock, clock.sleep)

    def test_already_green(self) -> None:
        c = Clock()
        self.assertTrue(self.ask(api_of(c, 0, True), c))
        self.assertEqual(c.now, 0)

    def test_waits_for_the_running_tests(self) -> None:
        c = Clock()
        self.assertTrue(self.ask(api_of(c, 3000, True), c))
        self.assertGreaterEqual(c.now, 3000)

    def test_red_or_superseded_run(self) -> None:
        c = Clock()
        self.assertFalse(self.ask(api_of(c, 600, False), c))
        self.assertLess(c.now, 700)

    def test_waits_inside_the_run_it_asks_about(self) -> None:
        for green in (True, False):
            c = Clock()
            self.assertEqual(self.ask(api_of(c, 1200, green, asks_itself=True), c), green)
            self.assertLess(c.now, 1300)

    def test_no_run_at_all_and_other_contexts_do_not_count(self) -> None:
        c = Clock()
        self.assertFalse(self.ask(api_of(c, None, False), c))

    def test_only_success_counts(self) -> None:
        c = Clock()
        self.assertFalse(self.ask(api_of(c, 0, True, "failure"), c))

    def test_api_errors_never_pass(self) -> None:
        c = Clock()

        def broken(path: str) -> Any:
            raise OSError("down")

        self.assertFalse(self.ask(broken, c))

    def test_gives_up_before_the_job_timeout(self) -> None:
        c = Clock()
        self.assertFalse(self.ask(api_of(c, 1e9, True), c))
        self.assertLess(c.now, 180 * 60)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Unit tests for release_static.py. Run: python3 tool/release_static_test.py"""
import os
import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import ci_reuse_pr_results as reuse  # noqa: E402
import release_static as s  # noqa: E402

REPO = "o/r"
ANALYZE = reuse.ANALYSIS_STEPS[0]


def job(name, conclusion="success", steps=()):
    return {"name": name, "conclusion": conclusion, "html_url": f"https://x/{name}",
            "steps": [{"name": n, "conclusion": c} for n, c in steps]}


def checks(conclusion):
    steps = [(n, conclusion if n == ANALYZE else "success") for n in reuse.RELEASE_ANALYSIS]
    return job("tests (checks)", conclusion, steps)


def api(runs=(), statuses=(), event="push"):
    """[runs]: the jobs of each release.yml run of the commit, newest first."""

    def call(path):
        if "/commits/M/status?" in path:
            return {"statuses": [{"context": c, "state": state} for c, state in statuses]}
        if "workflows/release.yml/runs?head_sha=M" in path:
            return {"workflow_runs": [
                {"id": i, "head_sha": "M", "event": event, "head_repository": {"full_name": REPO}}
                for i in range(len(runs))]}
        if m := re.search(r"runs/(\d+)/jobs", path):
            return {"total_count": len(runs[int(m[1])]), "jobs": runs[int(m[1])]}
        if path.endswith("git/commits/M"):
            return {"tree": {"sha": "T"}, "parents": [{"sha": "B"}]}
        raise AssertionError(path)

    return call


def look(**kw):
    return s.look(api(**kw), REPO, "M")


class StaticTest(unittest.TestCase):
    def test_a_status_settles_it(self):
        for context in ("release-gate", "release-static"):
            self.assertEqual(look(statuses=[(context, "success")])["state"], "passed")
            self.assertEqual(look(statuses=[(context, "failure")])["state"], "open")
        self.assertEqual(look(statuses=[("gate", "success")])["state"], "open")

    def test_what_is_red_is_named(self):
        got = look(runs=[[checks("failure"), job("tests (3)", "cancelled")]])
        self.assertEqual(got["state"], "red")
        self.assertIn(f"tests (checks): {ANALYZE}", got["why"])
        self.assertNotIn("tests (3)", got["why"])
        self.assertEqual(look(runs=[[job("build (arm64-v8a)", "timed_out")]])["state"], "red")
        # Not one of what release-gate needs.
        self.assertEqual(look(runs=[[job("suite-timings", "failure")]])["state"], "open")

    def test_a_release_by_hand_can_be_tried_again_unless_the_analysis_is_red(self):
        flaky = [job("tests (3)", "failure"), job("build (x86_64) / build", "failure"), checks("success")]
        got = look(runs=[flaky], event="workflow_dispatch")
        self.assertEqual((got["state"], got["analysis"]), ("open", True))
        self.assertEqual(look(runs=[flaky])["state"], "red")  # A push can be run again.
        self.assertEqual(look(runs=[[checks("failure")]], event="workflow_dispatch")["state"], "red")
        infra = job("tests (checks)", "failure", [("Flutter pub get", "failure")])
        self.assertEqual(look(runs=[[infra]], event="workflow_dispatch")["state"], "open")

    def test_red_once_and_green_once_is_not_red(self):
        runs = [[checks("failure")], [checks("success")]]
        for order in (runs, runs[::-1]):
            got = look(runs=order)
            self.assertEqual((got["state"], got["analysis"]), ("open", True))

    def test_nothing_known(self):
        got = look()
        self.assertEqual((got["state"], got["analysis"]), ("open", False))
        self.assertTrue(got["why"])

    def test_a_whole_green_run_passes_without_its_status(self):
        units = [job(f"tests ({i})", steps=[(reuse.UNIT_STEP.format(i, 9), "success")]) for i in range(9)]
        packages = [job(n, steps=[(reuse.PACKAGE_STEP, "success")]) for n in reuse.RELEASE_PACKAGES]
        self.assertEqual(look(runs=[[checks("success"), *units, *packages]])["state"], "passed")
        self.assertEqual(look(runs=[[checks("success"), *units[1:], *packages]])["state"], "open")

    def test_the_parts_are_what_the_seal_needs(self):
        text = (Path(__file__).resolve().parent.parent / ".github/workflows/release.yml").read_text(encoding="utf-8")
        self.assertRegex(text, r"\n  mark-publishable:\n    needs: \[build, tests\]\n")


if __name__ == "__main__":
    unittest.main()

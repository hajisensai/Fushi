#!/usr/bin/env python3
"""Unit tests for release_admission.py. Run: python3 tool/release_admission_test.py"""
import contextlib
import io
from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import release_admission as a

SHA = "a" * 40


def job(name, status="completed", conclusion="success", runner="GitHub Actions 1"):
    done = status == "completed"
    return {"name": name, "status": status, "conclusion": conclusion if done else None,
            "runner_name": runner if status != "queued" else ""}


class GitHub:
    """runs: workflow -> runs; jobs: run id -> jobs. [steps] change it, one per sleep."""

    def __init__(self, runs=None, jobs=None, steps=()):
        self.runs, self.jobs, self.steps = runs or {}, jobs or {}, list(steps)
        self.slept = self.errors = 0

    def sleep(self, seconds):
        self.slept += seconds
        if self.steps:
            self.steps.pop(0)(self)

    def api(self, path):
        if self.errors:
            self.errors -= 1
            raise OSError("down")
        if m := re.fullmatch(rf"repos/o/r/actions/workflows/([^/]+)/runs\?head_sha={SHA}&per_page=100", path):
            return {"workflow_runs": self.runs.get(m[1], [])}
        if m := re.fullmatch(r"repos/o/r/actions/runs/(\d+)/jobs\?per_page=100", path):
            return {"jobs": self.jobs.get(int(m[1]), [])}
        m = re.fullmatch(r"repos/o/r/actions/runs/(\d+)", path)
        return next(r for runs in self.runs.values() for r in runs if r["id"] == int(m[1]))


def run(ident, status, conclusion=None, event="push", sha=SHA):
    return {"id": ident, "status": status, "conclusion": conclusion, "event": event, "head_sha": sha,
            "head_branch": "develop"}


class Quiet(unittest.TestCase):
    def setUp(self):
        out = contextlib.redirect_stdout(io.StringIO())
        out.__enter__()
        self.addCleanup(out.__exit__, None, None, None)


class AdmitTest(Quiet):
    def admit(self, *runs, jobs=None, hub=None):
        hub = hub or GitHub({"release.yml": list(runs)}, jobs)
        return a.admit(a.patient(hub.api, hub.sleep), "o/r", SHA, hub.sleep)

    def test_started_or_ended(self):
        for r in (run(1, "in_progress"), run(1, "completed", "success"), run(1, "completed", "failure")):
            self.assertTrue(self.admit(r))

    def test_queued_with_jobs_at_work_has_started(self):
        # Run 53091766962: eleven jobs at work, `queued` because others waited for a machine.
        for first in (job("tests (1)", "in_progress"), job("host-test-libs")):
            self.assertTrue(self.admit(run(1, "queued"), jobs={1: [first, job("tests (2)", "queued")]}))

    def test_not_taken_up_steps_aside_at_once(self):
        skipped = job("publish-android", conclusion="skipped", runner="")
        for status in ("queued", "pending", "waiting", "requested"):
            hub = GitHub({"release.yml": [run(1, status)]}, {1: [job("tests", "queued"), skipped]})
            self.assertFalse(self.admit(hub=hub))
            self.assertEqual(hub.slept, 0)
        self.assertFalse(self.admit(run(1, "completed", "cancelled")))

    def test_a_release_by_hand_of_the_commit_counts(self):
        self.assertTrue(self.admit(run(1, "completed", "cancelled"), run(2, "in_progress", event="workflow_dispatch")))

    def test_no_run_is_believed_after_a_second_look(self):
        self.assertTrue(self.admit())
        late = GitHub(steps=[lambda h: h.runs.update({"release.yml": [run(1, "pending")]})])
        self.assertFalse(self.admit(hub=late))
        self.assertTrue(self.admit(run(1, "completed", "cancelled", sha="b" * 40)))

    def test_one_error_decides_nothing_many_build(self):
        hub = GitHub({"release.yml": [run(1, "pending")]})
        hub.errors = 3
        self.assertFalse(self.admit(hub=hub))
        hub.errors = 100
        self.assertTrue(self.admit(hub=hub))


class FollowTest(Quiet):
    def follow(self, r=None, jobs=(), steps=()):
        again = []
        hub = GitHub({"release-desktop.yml": [r] if r else []}, {7: list(jobs)}, steps)
        a.follow(hub.api, "o/r", SHA, lambda x: again.append(x["id"]), hub.sleep)
        return again

    def test_starts_again_what_was_cancelled_before_it_built(self):
        aside = [job("admission", conclusion="cancelled"), job("windows / windows", conclusion="cancelled", runner="")]
        for jobs in (aside, []):
            self.assertEqual(self.follow(run(7, "completed", "cancelled"), jobs), [7])

    def test_leaves_alone_what_built_runs_or_is_by_hand(self):
        built = [job("admission"), job("windows / windows", conclusion="cancelled")]
        self.assertEqual(self.follow(run(7, "completed", "cancelled"), built), [])
        for r in (None, run(7, "completed", "success"), run(7, "completed", "failure"), run(7, "pending"),
                  run(7, "in_progress"), run(7, "completed", "cancelled", event="workflow_dispatch")):
            self.assertEqual(self.follow(r), [])

    def test_waits_for_an_admission_that_is_deciding(self):
        def decided(hub):
            hub.runs["release-desktop.yml"][0].update(status="completed", conclusion="cancelled")
            hub.jobs[7] = [job("admission", conclusion="cancelled")]
        self.assertEqual(self.follow(run(7, "in_progress"), [job("admission", "in_progress")], [decided]), [7])


if __name__ == "__main__":
    unittest.main()

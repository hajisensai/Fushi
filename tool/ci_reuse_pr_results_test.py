#!/usr/bin/env python3
"""Tests of tool/ci_reuse_pr_results.py (offline; run by ci-config-gate.yml)."""
import re
import unittest
from pathlib import Path

import ci_reuse_pr_results as r

REPO = "o/r"
WORKFLOWS = Path(__file__).resolve().parent.parent / ".github" / "workflows"


def job(name, steps, conclusion="success", step="success"):
    return {
        "name": name,
        "conclusion": conclusion,
        "steps": [{"name": s, "conclusion": step} for s in steps],
    }


def full_jobs(n=9):
    return [
        job("build (analysis) / build", r.ANALYSIS_STEPS),
        *[job(p, [r.PACKAGE_STEP]) for p in r.PACKAGE_JOBS],
        *[job(f"unit-tests ({i}/{n})", [r.UNIT_STEP.format(i, n)]) for i in range(n)],
    ]


def release_jobs(n=9):
    return [
        job(r.RELEASE_CHECKS, r.ANALYSIS_STEPS),
        *[job(p, [r.PACKAGE_STEP]) for p in r.RELEASE_PACKAGES],
        *[job(f"tests ({i})", [r.UNIT_STEP.format(i, n)]) for i in range(n)],
    ]


def api(jobs, *, tree="T", behind=0, parents=("B", "H"), head_repo=REPO, statuses=(), releases=()):
    """[releases]: (run fields, jobs) of release.yml on M."""
    def call(path):
        if "/commits/M/status?" in path:
            return {"statuses": [{"context": c, "state": s} for c, s in statuses]}
        if path.endswith("git/commits/M"):
            return {"tree": {"sha": "T"}, "parents": [{"sha": p} for p in parents]}
        if path.endswith("git/commits/H"):
            return {"tree": {"sha": tree}, "parents": []}
        if path.endswith("compare/B...H"):
            return {"behind_by": behind}
        if "workflows/main.yml/runs?head_sha=H&" in path:
            return {"workflow_runs": [{"id": 7, "head_repository": {"full_name": head_repo}}]}
        if "workflows/release.yml/runs?head_sha=M&" in path:
            defaults = {"head_sha": "M", "event": "push", "head_repository": {"full_name": REPO}}
            return {"workflow_runs": [{"id": 90 + i, **defaults, **f} for i, (f, _) in enumerate(releases)]}
        if m := re.search(r"runs/9(\d)/jobs", path):
            own = releases[int(m[1])][1]
            return {"total_count": len(own), "jobs": own}
        page = int(re.search(r"runs/7/jobs\?per_page=100&page=(\d+)", path)[1])
        return {"total_count": len(jobs), "jobs": jobs[(page - 1) * 5 : page * 5]}

    return call


def decide(jobs, event="push", **kw):
    return r.decide(api(jobs, **kw), REPO, "M", event)[0]


NOTHING = {"full": False, "analysis": False}


class ReuseTest(unittest.TestCase):
    def test_same_tree_and_full_hosted_run(self):
        self.assertEqual(decide(full_jobs()), {"full": True, "analysis": True})

    def test_a_commit_with_the_release_gate_is_not_tested_again(self):
        for event in ("push", "workflow_dispatch", "release"):
            got = decide([], event, statuses=[("release-gate", "success")])
            self.assertEqual(got, {"full": True, "analysis": True})
        for other in (("release-gate", "failure"), ("gate", "success")):
            got = decide([], "workflow_dispatch", statuses=[other])
            self.assertEqual(got, NOTHING)

    def test_fast_gate_proves_only_the_analysis(self):
        jobs = [job("build (combined) / build", r.ANALYSIS_STEPS)]
        jobs += [job(p, [r.PACKAGE_STEP]) for p in r.PACKAGE_JOBS]
        self.assertEqual(decide(jobs), {"full": False, "analysis": True})

    def test_other_content_or_event_reuses_nothing(self):
        for kw in (
            {"tree": "other"},
            {"behind": 1},
            {"parents": ("B",)},
            {"head_repo": "fork/r"},
            {"event": "release"},
        ):
            with self.subTest(kw):
                self.assertEqual(decide(full_jobs(), **kw), NOTHING)

    def test_a_release_by_hand_takes_the_results_of_the_pr_too(self):
        self.assertEqual(decide(full_jobs(), "workflow_dispatch"), {"full": True, "analysis": True})

    def test_a_push_run_without_packages_still_tested_the_commit(self):
        """While debug builds are paused no push run writes release-gate; betas ran it all again."""
        other = {"tree": "other"}
        for event in ("push", "workflow_dispatch"):
            got = decide([], event, releases=[({}, release_jobs())], **other)
            self.assertEqual(got, {"full": True, "analysis": True})
        self.assertEqual(decide([], "release", releases=[({}, release_jobs())], **other), NOTHING)
        for fields in ({"head_sha": "X"}, {"event": "release"}, {"head_repository": {"full_name": "fork/r"}}):
            with self.subTest(fields):
                self.assertEqual(decide([], releases=[(fields, release_jobs())], **other), NOTHING)

    def test_a_part_that_did_not_run_in_a_release_run_is_not_full(self):
        for i in range(len(release_jobs())):
            for change in ("missing", "red", "step skipped"):
                jobs = release_jobs()
                if change == "missing":
                    del jobs[i]
                elif change == "red":
                    jobs[i]["conclusion"] = "failure"
                else:
                    jobs[i]["steps"][0]["conclusion"] = "skipped"
                with self.subTest(i=i, change=change):
                    got = decide([], "workflow_dispatch", releases=[({}, jobs)], tree="other")
                    self.assertFalse(got["full"])
                    self.assertEqual(got["analysis"], i != 0)

    def test_unit_shards_of_two_runs_do_not_add_up(self):
        jobs = release_jobs()
        halves = [({}, jobs[:8]), ({}, jobs[:4] + jobs[8:])]
        self.assertEqual(decide([], releases=halves, tree="other"), {"full": False, "analysis": True})

    def test_the_lints_gate_counts_only_for_a_push(self):
        jobs = release_jobs()
        jobs[0] = job(r.RELEASE_CHECKS, r.RELEASE_ANALYSIS)
        by_hand = [({"event": "workflow_dispatch"}, jobs)]
        self.assertEqual(decide([], releases=by_hand, tree="other"), NOTHING)
        self.assertTrue(decide([], "workflow_dispatch", releases=by_hand, tree="other")["full"])

    def test_a_missing_red_or_skipped_part_is_not_full(self):
        for i in range(len(full_jobs())):
            for change in ("missing", "red", "step skipped"):
                jobs = full_jobs()
                if change == "missing":
                    del jobs[i]
                elif change == "red":
                    jobs[i]["conclusion"] = "failure"
                else:
                    jobs[i]["steps"][0]["conclusion"] = "skipped"
                with self.subTest(i=i, change=change):
                    self.assertFalse(decide(jobs)["full"])

    def test_names_match_the_workflows(self):
        """A renamed job or step would silently turn the reuse off."""
        main = (WORKFLOWS / "main.yml").read_text(encoding="utf-8")
        android = (WORKFLOWS / "_build-android.yml").read_text(encoding="utf-8")
        for step in r.ANALYSIS_STEPS:
            self.assertIn(f"- name: {step}\n", android)
        self.assertIn(f"- name: {r.PACKAGE_STEP}\n", main)
        groups = ", ".join(f'"{p.split("(")[1].rstrip(")")}"' for p in r.PACKAGE_JOBS)
        self.assertIn(f"  PACKAGE_GROUPS: '[{groups}]'\n", main)
        self.assertIn("group: ${{ fromJSON(needs.plan.outputs.package_groups) }}\n", main)
        self.assertIn("""'["analysis","android"]' || '["combined"]'""", main)
        shard = "${{ matrix.shard }}", "${{ strategy.job-total }}"
        self.assertIn("name: unit-tests ({}/{})\n".format(*shard), main)
        self.assertIn(f"- name: {r.UNIT_STEP.format(*shard)}\n", main)
        release = (WORKFLOWS / "release.yml").read_text(encoding="utf-8")
        for step in (*r.ANALYSIS_STEPS, r.PACKAGE_STEP, r.UNIT_STEP.format("${{ matrix.part }}", r.RELEASE_UNITS)):
            self.assertIn(f"- name: {step}\n", release)
        self.assertIn("name: tests (${{ matrix.part }})\n", release)
        parts = ",".join(f'"{p[len("tests ("):-1]}"' for p in (
            r.RELEASE_CHECKS, *r.RELEASE_PACKAGES, *(f"tests ({i})" for i in range(r.RELEASE_UNITS))))
        self.assertIn(f"'[{parts}]'", release)


if __name__ == "__main__":
    unittest.main()

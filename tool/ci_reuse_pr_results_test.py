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


def api(jobs, *, tree="T", behind=0, parents=("B", "H"), head_repo=REPO, statuses=()):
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
            {"event": "workflow_dispatch"},
            {"event": "release"},
        ):
            with self.subTest(kw):
                self.assertEqual(decide(full_jobs(), **kw), NOTHING)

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


if __name__ == "__main__":
    unittest.main()
